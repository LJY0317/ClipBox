# Filenames

Filenames carry a stable media ID, but the archive database decides what is a duplicate. Files can be renamed or moved.

| Source | Name |
| --- | --- |
| X | `x_{user ID}_{date}_@{handle}_{media ID}_{width}x{height}.{ext}` |
| Instagram and private sites with a direct file | `@{creator}_{date}_{post ID}_{media ID}_{width}x{height}.{ext}` |
| Anything yt-dlp downloads | `{title} [{media ID}].{ext}` |

Parts that are unknown are left out, except the X user ID, which becomes `unknown-user`.

```text
x_2244994945_2026-09-08_@ExampleUser_9002_1280x720.mp4
x_2244994945_2026-09-08_@ExampleUser_PhotoTokenABC_2048x1365.jpg
```

- The X user ID identifies the author. The handle is only what it was at the time and can change.
- The date is when the post was published, not when ClipBox downloaded it, so a second download gets the same name. The archive keeps the download time as `downloaded_at` and the post ID as `source_id`.
- When X gives no numeric media ID, as for photos, ClipBox uses the stable token in the media address. The post ID and position are the last resort.

Filenames cannot be customized yet; see the [roadmap](../ROADMAP.md).
