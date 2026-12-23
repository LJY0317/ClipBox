# Media types

ClipBox separates primary media from optional derivative/sidecar assets.

## Primary media

Built-in collection synchronization currently understands these selectable primary media types:

- Videos
- Photos
- Animated media

All three are enabled by default. The app shows the choice for X, the only built-in site with more than one type. The CLI accepts a comma-separated `--media-types` list for links and collections.

For X, gallery-dl is used only to enumerate the authenticated timeline and identify the best direct asset URL. Photos use the original-size image request when X/gallery-dl makes it available. Animated GIF-style X media is normally served as MP4 and ClipBox preserves that file rather than converting it to GIF.

YouTube's current built-in Liked/Watch Later collections yield video items, so a request for only photos or animated media is refused.

Instagram Saved is intentionally video-only in the current built-in integration. ClipBox accepts video/Reels assets returned by gallery-dl and skips saved photos rather than silently expanding the scope of the feature.

## Optional extras planned separately

Common download tools also expose useful secondary assets:

- audio-only extraction
- subtitles and automatic captions
- thumbnails / cover art
- description and metadata sidecars

ClipBox keeps these out of the default primary-media archive because they have different semantics. Audio-only output is a derivative of a video; subtitles, thumbnails, and metadata are sidecars. They should be individually opt-in so a single saved post does not unexpectedly expand into many files.
