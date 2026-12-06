import Foundation

struct CollectionPageState: Sendable, Equatable {
    let collection: String
    let nextCursor: String?
}

/// Observations only: never log URLs, cursor values, response bodies or authentication data.
public struct CollectionDiagnostic: Codable, Equatable, Sendable {
    public let collection: String
    public let pages: Int
    public let entries: Int
    public let lastPageEntries: Int
    public let stop: String
    public var stopDescription: String {
        switch stop {
        case "no_next_cursor": "Site returned no next cursor; full coverage unverified"
        case "repeated_cursor": "Site repeated its cursor"
        case "empty_page_with_cursor": "Empty page with a continuation cursor"
        case "stopped_with_next_cursor": "Stopped while a next cursor was available (limit or interruption)"
        case "request_failed_or_cancelled": "Request failed or was cancelled"
        case "unrecognized_response": "Response structure not recognized"
        default: "Termination reason unavailable"
        }
    }
}

enum GalleryBridge {
    static func interpreter(for executable: URL) -> URL? {
        guard let file = try? FileHandle(forReadingFrom: executable) else { return nil }
        defer { try? file.close() }
        guard let bytes = try? file.read(upToCount: 512),
              let first = String(data: bytes, encoding: .utf8)?.components(separatedBy: .newlines).first,
              first.hasPrefix("#!/"), !first.contains("/env ") else { return nil }
        let path = String(first.dropFirst(2))
        guard !path.contains(" "), URL(fileURLWithPath: path).lastPathComponent.hasPrefix("python"),
              FileManager.default.isExecutableFile(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    static func authObservation(_ stderr: String) -> BrowserAuthSample? {
        let lines = stderr.split(separator: "\n").filter { $0.hasPrefix("CLIPBOX_AUTH ") }
        guard lines.count == 1, let line = lines.first,
              let sample = try? JSONDecoder().decode(BrowserAuthSample.self, from: Data(line.dropFirst(13).utf8)),
              sample.isValid else { return nil }
        return sample
    }

    static func diagnostics(_ stderr: String) -> [CollectionDiagnostic] {
        stderr.split(separator: "\n").compactMap { line in
            guard line.hasPrefix("CLIPBOX_SCAN ") else { return nil }
            return try? JSONDecoder().decode(CollectionDiagnostic.self, from: Data(line.dropFirst(13).utf8))
        }
    }

    /// Pagination cursors are process-memory state only. They are parsed from the
    /// bridge control channel and must never be copied into diagnostics or logs.
    static func pageStates(_ stderr: String) -> [CollectionPageState] {
        stderr.split(separator: "\n").compactMap { line in
            guard line.hasPrefix("CLIPBOX_PAGESTATE "),
                  let data = line.dropFirst(18).data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let collection = object["collection"] as? String else { return nil }
            return CollectionPageState(collection: collection, nextCursor: object["nextCursor"] as? String)
        }
    }

    /// Machine control/telemetry lines are not error text. In particular,
    /// a floating-point duration may contain a number such as "429".
    static func stderrWithoutPrivatePageState(_ stderr: String) -> String {
        stderr.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix("CLIPBOX_PAGESTATE ") && !$0.hasPrefix("CLIPBOX_IDENTITY ")
                && !$0.hasPrefix("CLIPBOX_AUTH ") && !$0.hasPrefix("CLIPBOX_SCAN ")
                && !$0.hasPrefix("CLIPBOX_BOUNDARY ") }
            .joined(separator: "\n")
    }

    static func boundaryObservation(_ stderr: String, exitCode: Int32) -> BridgeBoundaryObservation? {
        let lines = stderr.split(separator: "\n").filter { $0.hasPrefix("CLIPBOX_BOUNDARY ") }
        guard lines.count == 1, let line = lines.first,
              let sample = try? JSONDecoder().decode(BridgeBoundarySample.self, from: Data(line.dropFirst(17).utf8)) else { return nil }
        return BridgeBoundaryObservation(phase: sample.phase, failure: sample.failure, exitCode: exitCode)
    }

    // Runs in the installed gallery-dl interpreter. Its internal hooks are isolated here;
    // X endpoints and pagination remain owned by gallery-dl. No persistent cookie cache.
    // Count only browser-loader/keychain call boundaries, never arguments or
    // returned values. Optional upstream hooks may be unavailable on some versions.
    private static let authPrelude = #"""
import atexit, json, sys, time
from gallery_dl import cookies

auth_counts = dict(cookieLoads=0, cookieLoadSeconds=0.0)
def observe_auth(name, count_key, seconds_key):
    original = getattr(cookies, name, None)
    if not callable(original):
        return
    auth_counts[count_key] = 0
    auth_counts[seconds_key] = 0.0
    def observed(*args, **kwargs):
        start = time.monotonic()
        auth_counts[count_key] += 1
        try:
            return original(*args, **kwargs)
        finally:
            auth_counts[seconds_key] += time.monotonic() - start
    setattr(cookies, name, observed)

observe_auth('load_cookies', 'cookieLoads', 'cookieLoadSeconds')
observe_auth('_get_mac_keyring_password', 'keychainRequests', 'keychainSeconds')

# The installed gallery-dl helper invokes security through this boundary.
# Never inspect its stdout, stderr, arguments beyond the program/verb, or key.
original_communicate = getattr(cookies, 'Popen_communicate', None)
if callable(original_communicate):
    auth_counts['securityCommands'] = 0
    auth_counts['securityCommandFailures'] = 0
    def observe_communicate(*args):
        is_keychain = len(args) >= 2 and args[0] in ('security', '/usr/bin/security') and args[1] == 'find-generic-password'
        if not is_keychain:
            return original_communicate(*args)
        auth_counts['securityCommands'] += 1
        try:
            result = original_communicate(*args)
            if result[0].returncode != 0:
                auth_counts['securityCommandFailures'] += 1
            return result
        except BaseException:
            auth_counts['securityCommandFailures'] += 1
            raise
    cookies.Popen_communicate = observe_communicate

# One bounded observation per bridge process. No exception message, traceback,
# URL, account identifier, or response text crosses into the journal.
bridge_phase = 'setup'
bridge_failure = None
bridge_failure_phase = None
def observe_failure(exc):
    global bridge_failure, bridge_failure_phase
    name = type(exc).__name__
    allowed = ('KeyError', 'TypeError', 'AttributeError', 'ValueError',
               'IndexError', 'RuntimeError', 'ImportError', 'ModuleNotFoundError',
               'AuthRequired', 'AuthorizationError', 'AbortExtraction',
               'HttpError', 'ConnectionError', 'Timeout', 'ReadTimeout',
               'StopExtraction', 'NotFoundError', 'OSError')
    if name == 'StopExtraction':
        return
    # Preserve the first failure boundary even if later collection work succeeds.
    if bridge_failure is None:
        bridge_failure = name if name in allowed else 'other'
        bridge_failure_phase = bridge_phase

def report_boundary():
    sys.stderr.write('CLIPBOX_BOUNDARY ' + json.dumps(
        dict(phase=bridge_failure_phase or bridge_phase, failure=bridge_failure), separators=(',', ':')) + '\n')
atexit.register(report_boundary)

atexit.register(lambda: sys.stderr.write('CLIPBOX_AUTH ' + json.dumps(auth_counts, separators=(',', ':')) + '\n'))
"""#

    static var script: String { authPrelude + "\n" + scriptBody }

    private static let scriptBody = #"""
import sys, json, atexit, os, copy, re, urllib.parse
from gallery_dl import cookies
from gallery_dl.extractor import twitter

store = sys.argv.pop(1)
if store:
    if os.path.basename(store) != 'Cookies.binarycookies':
        raise SystemExit('Unsupported Safari cookie file')
    cookies._safari_cookies_database = lambda: open(store, 'rb')

try:
    bridge_options = json.loads(sys.stdin.readline() or '{}')
except Exception:
    bridge_options = {}
page_mode = bool(bridge_options.get('pageMode'))
resume_cursors = bridge_options.get('cursors') or {}
expected_owner = bridge_options.get('expectedOwnerID')

if bridge_options.get('verifyOwner'):
    spec = bridge_options['cookieSpec']
    proof = clipbox_identity(spec)
    bridge_phase = 'approval'
    # The parent validates the proof and takes the owner lease before timeline
    # requests. Never print the proof to normal diagnostics or log cookies.
    sys.stderr.write('CLIPBOX_IDENTITY ' + json.dumps(proof, separators=(',', ':')) + '\n')
    sys.stderr.flush()
    if sys.stdin.readline().strip() != 'proceed':
        raise SystemExit(3)
    expected_owner = proof['serverUserID'] if proof['serverVerified'] else None


original_init_cursor = twitter.TwitterExtractor._init_cursor
def init_cursor(self):
    key = 'Likes' if self.subcategory == 'likes' else ('Bookmarks' if self.subcategory == 'bookmark' else None)
    if key and key in resume_cursors:
        return resume_cursors[key]
    return original_init_cursor(self)
twitter.TwitterLikesExtractor._init_cursor = init_cursor
twitter.TwitterBookmarkExtractor._init_cursor = init_cursor

def small_thumbnail(url):
    if not isinstance(url, str) or not url.startswith('https://pbs.twimg.com/'):
        return url
    head = url.split('?', 1)[0]
    base, dot, ext = head.rpartition('.')
    if dot and ext and '/' not in ext:
        return base + '?format=' + ext + '&name=small'
    return url

# The timeline response already contains a poster/media image URL. Preserve one
# representative small-image URL per post in output metadata without making an
# additional X timeline or post-detail request.
original_extract_files = twitter.TwitterExtractor._extract_files
def extract_files(self, data, tweet):
    files = original_extract_files(self, data, tweet)
    try:
        media = data.get('extended_entities', {}).get('media') or ()
        thumbnail = next((m.get('media_url_https') or m.get('media_url') for m in media
                          if m.get('media_url_https') or m.get('media_url')), None)
        thumbnail = small_thumbnail(thumbnail)
        if thumbnail:
            for file in files:
                file.setdefault('clipbox_thumbnail', thumbnail)
    except Exception:
        pass
    return files
twitter.TwitterExtractor._extract_files = extract_files

observations = {}
page_state = {}
terminators = {}
original_call = twitter.TwitterAPI._call
def without_instructions(value):
    value = copy.deepcopy(value)
    def walk(node):
        if isinstance(node, dict):
            for key in list(node):
                if key == 'instructions' and isinstance(node[key], list):
                    node[key] = []
                else:
                    walk(node[key])
        elif isinstance(node, list):
            for child in node: walk(child)
    walk(value)
    return value

def call(self, endpoint, params, *args, **kwargs):
    global bridge_phase
    bridge_phase = 'request'
    kind = endpoint.rsplit('/', 1)[-1]
    if expected_owner:
        try:
            twid = self.extractor.cookies.get('twid', domain=self.extractor.cookies_domain)
            decoded = urllib.parse.unquote(twid or '').strip('"')
            match = re.search(r'(?:^|&)u=(\d+)(?:&|$)', decoded)
            if not match or match.group(1) != str(expected_owner):
                raise RuntimeError('CLIPBOX_ACCOUNT_CHANGED')
        except Exception as exc:
            observe_failure(exc)
            raise RuntimeError('CLIPBOX_ACCOUNT_CHANGED')
    if kind not in ('Likes', 'Bookmarks'):
        try:
            return original_call(self, endpoint, params, *args, **kwargs)
        except Exception as exc:
            observe_failure(exc)
            raise
    if page_mode and kind in terminators:
        # End this extractor after exactly one real server page. gallery-dl sees
        # a normal empty-instructions response, while no second network call is made.
        return terminators[kind]
    stat = observations.setdefault(kind, dict(collection=kind, pages=0, entries=0,
        lastPageEntries=0, stop='interrupted_or_error'))
    try:
        data = original_call(self, endpoint, params, *args, **kwargs)
    except Exception as exc:
        stat['stop'] = 'request_failed_or_cancelled'
        observe_failure(exc)
        raise
    bridge_phase = 'response'
    stat['pages'] += 1
    ids = set()
    bottom = None
    instructions = False
    def walk(value):
        nonlocal bottom, instructions
        if isinstance(value, dict):
            if isinstance(value.get('instructions'), list): instructions = True
            entry = value.get('entryId', '')
            if isinstance(entry, str) and entry.startswith('tweet-'): ids.add(entry)
            if value.get('cursorType') == 'Bottom': bottom = value.get('value')
            for child in value.values(): walk(child)
        elif isinstance(value, list):
            for child in value: walk(child)
    walk(data)
    stat['lastPageEntries'] = len(ids)
    stat['entries'] += len(ids)
    try: previous = json.loads(params.get('variables', '{}')).get('cursor')
    except (TypeError, ValueError): previous = None
    if not instructions: stop = 'unrecognized_response'
    elif not bottom: stop = 'no_next_cursor'
    elif bottom == previous: stop = 'repeated_cursor'
    elif not ids: stop = 'empty_page_with_cursor'
    else: stop = 'stopped_with_next_cursor'
    stat['stop'] = stop
    if page_mode:
        next_cursor = bottom if bottom and bottom != previous else None
        page_state[kind] = next_cursor
        terminators[kind] = without_instructions(data)
    return data
twitter.TwitterAPI._call = call

def report():
    for stat in observations.values():
        sys.stderr.write('CLIPBOX_SCAN ' + json.dumps(stat) + '\n')
    if page_mode:
        for kind in ('Likes', 'Bookmarks'):
            if kind in observations:
                sys.stderr.write('CLIPBOX_PAGESTATE ' + json.dumps(dict(
                    collection=kind, nextCursor=page_state.get(kind)), separators=(',', ':')) + '\n')
atexit.register(report)
# gallery-dl may catch exceptions internally, so observe extractor failures
# before its job layer turns them into an exit status.
original_items = twitter.TwitterExtractor.items
def observed_items(self):
    global bridge_phase
    bridge_phase = 'extract'
    try:
        yield from original_items(self)
    except Exception as exc:
        # An API exception already records the request boundary; otherwise
        # the failure belongs to extractor response processing.
        observe_failure(exc)
        raise
twitter.TwitterExtractor.items = observed_items
from gallery_dl import main
try:
    bridge_phase = 'extract'
    main()
except Exception as exc:
    observe_failure(exc)
    raise
"""#

    private static let identityFunction = #"""
from gallery_dl import config, cookies, extractor
from gallery_dl.extractor import common, twitter
import re, urllib.parse

def clipbox_identity(spec):
    global bridge_phase
    bridge_phase = 'cookieLoad'
    try:
        return clipbox_identity_impl(spec)
    except Exception as exc:
        observe_failure(exc)
        raise

def clipbox_identity_impl(spec):
    global bridge_phase
    config.set(("cache",), "file", None)
    obj = extractor.find('https://x.com/i/bookmarks')
    obj.initialize()
    loaded = cookies.load_cookies(spec)
    common.CACHE_COOKIES[tuple(spec)] = loaded
    for cookie in loaded:
        obj.cookies.set_cookie(cookie)

    bridge_phase = 'identity'
    auth_present = obj.cookies.get('auth_token', domain=obj.cookies_domain) is not None
    twid = obj.cookies.get('twid', domain=obj.cookies_domain)
    claimed = None
    if isinstance(twid, str):
        decoded = urllib.parse.unquote(twid).strip('"')
        match = re.search(r'(?:^|&)u=(\d+)(?:&|$)', decoded)
        if match:
            claimed = match.group(1)

    result = dict(connected=bool(auth_present), cookieUserID=claimed,
                  serverUserID=None, handle=None, serverVerified=False)
    if auth_present and claimed:
        obj.api = twitter.TwitterAPI(obj)
        user = obj.api.user_by_rest_id(claimed)
        if isinstance(user, dict) and user.get('rest_id'):
            core = user.get('core') or user.get('legacy') or {}
            result['serverUserID'] = str(user.get('rest_id'))
            result['handle'] = core.get('screen_name')
            result['serverVerified'] = result['serverUserID'] == claimed

    return result
"""#

    static var verifiedPageScript: String { authPrelude + "\n" + identityFunction + "\n" + scriptBody }

    static let identityScript = authPrelude + "\n" + identityFunction + "\n" + #"""
import sys, json, os, re, urllib.parse
from gallery_dl import cookies, extractor
from gallery_dl.extractor import twitter

store = sys.argv[1]
spec = json.loads(sys.argv[2])
if store:
    if os.path.basename(store) != 'Cookies.binarycookies':
        raise SystemExit('Unsupported Safari cookie file')
    cookies._safari_cookies_database = lambda: open(store, 'rb')

result = clipbox_identity(spec)
sys.stdout.write(json.dumps(result, separators=(',', ':')))
"""#
}
