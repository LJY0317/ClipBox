import XCTest
@testable import ClipBoxCore

extension XCTestCase {
    func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClipBoxTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    func waitUntil(_ condition: @escaping () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("The expected state was not reached")
    }
}

func writeExecutable(_ script: String, to url: URL) throws {
    try script.write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
}

/// Stand-ins for yt-dlp, gallery-dl and curl. Files in `directory` steer them:
/// a test calls `set` to change what the next run answers, and `calls` to see what was asked.
struct FakeTools {
    let directory: URL
    let archive: ArchiveStore

    init(in directory: URL) throws {
        self.directory = directory
        archive = try ArchiveStore(databaseURL: directory.appendingPathComponent("archive.sqlite3"))
        try writeExecutable(ytDlpScript, to: directory.appendingPathComponent("yt-dlp"))
        try writeExecutable(curlScript, to: directory.appendingPathComponent("curl"))
        // gallery-dl is run through the interpreter named in its first line.
        let interpreter = directory.appendingPathComponent("python-clipbox-test")
        try writeExecutable(galleryScript, to: interpreter)
        try writeExecutable("#!\(interpreter.path)\n", to: directory.appendingPathComponent("gallery-dl"))
        try set("identity", Self.identity("ExampleUser"))
    }

    func set(_ name: String, _ content: String) throws {
        try content.write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    func clear(_ name: String) throws {
        try FileManager.default.removeItem(at: directory.appendingPathComponent(name))
    }

    func calls(_ tool: String) -> [String] {
        let log = directory.appendingPathComponent("\(tool)-calls")
        return (try? String(contentsOf: log, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
    }

    var ytDlp: YtDlpClient {
        YtDlpClient(executableURL: directory.appendingPathComponent("yt-dlp"), ffmpegURL: URL(fileURLWithPath: "/usr/bin/true"))
    }
    var galleryDl: GalleryDlClient { GalleryDlClient(executableURL: directory.appendingPathComponent("gallery-dl")) }
    var curl: DirectMediaDownloader { DirectMediaDownloader(executableURL: directory.appendingPathComponent("curl")) }
    var coordination: URL { directory.appendingPathComponent("coordination") }

    func collections(adapters: PrivateAdapterManager? = nil) throws -> CollectionService {
        try CollectionService(
            archive: archive, ytDlp: ytDlp, galleryDl: galleryDl, directDownloader: curl,
            adapters: adapters ?? PrivateAdapterManager(rootDirectory: directory.appendingPathComponent("adapters")),
            coordinationDirectory: coordination
        )
    }

    func links() throws -> ClipBoxService {
        try ClipBoxService(archive: archive, ytDlp: ytDlp, galleryDl: galleryDl, directDownloader: curl)
    }

    static func identity(_ handle: String) -> String {
        #"{"connected":true,"cookieUserID":"424242","serverUserID":"424242","handle":"\#(handle)","serverVerified":true}"#
    }

    static func listing(_ media: String...) -> String { "[" + media.joined(separator: ",") + "]" }

    static func video(_ id: String, post: String) -> String {
        """
        [3,"https://video.twimg.com/ext_tw_video/\(id)/pu/vid/1280x720/v.mp4",{"tweet_id":\(post),"content":"Post \(post)","date":"2026-09-08 10:00:00","author":{"id":424242,"name":"ExampleUser"},"type":"video","extension":"mp4","width":1280,"height":720,"bitrate":2176000}]
        """
    }

    static func photo(_ id: String, post: String) -> String {
        """
        [3,"https://pbs.twimg.com/media/\(id)?format=jpg&name=orig",{"tweet_id":\(post),"content":"Post \(post)","date":"2026-09-08 10:00:00","author":{"id":424242,"name":"ExampleUser"},"type":"photo","filename":"\(id)","extension":"jpg","width":2048,"height":1365}]
        """
    }

    static func animation(_ id: String, post: String) -> String {
        """
        [3,"https://video.twimg.com/tweet_video/\(id).mp4",{"tweet_id":\(post),"content":"Post \(post)","date":"2026-09-08 10:00:00","author":{"id":424242,"name":"ExampleUser"},"type":"animated_gif","filename":"\(id)","extension":"mp4","width":640,"height":360}]
        """
    }
}

/// Files: `feed` (entries), `fail-<id>`, `hang`, `no-output`.
private let ytDlpScript = #"""
#!/bin/sh
dir=$(dirname "$0")
echo "$*" >> "$dir/yt-dlp-calls"
output=""; previous=""
for argument; do
  [ "$previous" = "--output" ] && output="$argument"
  previous="$argument"
done
id="${previous##*[=/]}"
fields="\"id\":\"$id\",\"display_id\":\"$id\",\"extractor_key\":\"Youtube\",\"webpage_url\":\"$previous\",\"title\":\"Video $id\",\"uploader\":\"Example Creator\",\"width\":1920,\"height\":1080"
case " $* " in
  *" --flat-playlist "*) echo "{\"entries\":$(cat "$dir/feed")}" ;;
  *" --dump-single-json "*)
    echo "{$fields,\"formats\":[{\"format_id\":\"360\",\"width\":640,\"height\":360,\"tbr\":800},{\"format_id\":\"1080\",\"width\":1920,\"height\":1080,\"tbr\":5000}]}" ;;
  *)
    if [ -f "$dir/fail-$id" ]; then echo "synthetic failure" >&2; exit 2; fi
    if [ -f "$dir/hang" ]; then printf partial > "$dir/$id.part"; exec /bin/sleep 20; fi
    echo 'CLIPBOX_PROGRESS {"downloaded_bytes":50,"total_bytes":200}'
    file="${output%/*}/$id.mp4"
    [ -f "$dir/no-output" ] || printf 'synthetic mp4 data' > "$file"
    echo "CLIPBOX_FILE {$fields,\"filepath\":\"$file\"}" ;;
esac
"""#

/// Files: `identity`; one response per kind of address (`likes`, `bookmarks`, `bookmarks-2` for
/// the page after `cursor-1`, `status`, `saved`); `<kind>-error`; `more` (a next page exists).
private let galleryScript = #"""
#!/bin/sh
dir=$(dirname "$0")
echo 'CLIPBOX_AUTH {"cookieLoads":1,"cookieLoadSeconds":0.01,"keychainRequests":1,"keychainSeconds":0.005,"securityCommands":1,"securityCommandFailures":0}' >&2
case "$2" in *user_by_rest_id*) cat "$dir/identity"; exit 0 ;; esac
input=$(cat)
for argument; do
  case "$argument" in
    https://x.com/*/likes) kind=likes ;;
    https://x.com/i/bookmarks) kind=bookmarks ;;
    https://x.com/*/status/*) kind=status ;;
    https://www.instagram.com/*) kind=saved ;;
    *) continue ;;
  esac
  echo "$kind" >> "$dir/gallery-dl-calls"
  if [ -f "$dir/$kind-error" ]; then cat "$dir/$kind-error" >&2; exit 1; fi
  case "$input" in
    *cursor-1*) kind="$kind-2" ;;
    *pageMode*) [ -f "$dir/more" ] && echo 'CLIPBOX_PAGESTATE {"collection":"Bookmarks","nextCursor":"cursor-1"}' >&2 ;;
  esac
  cat "$dir/$kind"
done
"""#

/// Files: `curl-status` (fail with this HTTP status), `curl-fail-once` (the same, one time),
/// `curl-hang-at` (the call number that never finishes).
private let curlScript = #"""
#!/bin/sh
dir=$(dirname "$0")
echo "$*" >> "$dir/curl-calls"
count=$(grep -c '' "$dir/curl-calls")
if [ -f "$dir/curl-status" ]; then cat "$dir/curl-status"; exit 22; fi
if [ -f "$dir/curl-fail-once" ]; then cat "$dir/curl-fail-once"; rm "$dir/curl-fail-once"; exit 22; fi
while [ "$#" -gt 0 ]; do
  if [ "$1" = "--output" ]; then shift; output="$1"; fi
  shift
done
printf 'synthetic mp4 data' > "$output"
if [ "$count" = "$(cat "$dir/curl-hang-at" 2>/dev/null)" ]; then exec /bin/sleep 20; fi
exit 0
"""#
