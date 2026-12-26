# Native video posts

One MP4 per post, not mixed with photos. No video covers or imports by URL.
Limit: 100 MiB, 90 seconds, H.264 or HEVC, one video stream and optionally
one audio stream, up to 4096 x 2160 pixels (or portrait). Ten video upload
attempts per creator per hour within the existing media limit.

## thin.ly Studio

Start in **New post** with text or **Add photos or videos**. Once the
media is ready, expand **Made for you** and choose **Edit** on the
highlight video to open Studio. A mixed selection opens the highlight
preview directly. Ordinary posts never need the editor.
Build in Public can end with a QR code for the signed-in creator;
Promote thin.ly links to thin.ly with "You create. thin.ly takes care
of the rest." above its QR code.
The timeline lives in the browser, not in saved post drafts. Download the
finished MP4 or choose **Use in post** before leaving the editor.

- Up to 10 clips and 250 MiB total: MP4 (100 MiB, 10 minutes, up to 4K)
  or JPEG, PNG and WebP (25 MiB, 40 megapixels each).
- Export: 720 x 1280 (9:16), 30 fps H.264, optional AAC. The timeline
  allows 90 seconds, or 89.9 with unmuted video to allow for audio padding.
  Export requires HTTPS or localhost and browser WebCodecs encoding
  support. Mute all clips to export without AAC.
- Deploy the Rails endpoint and 9:16 support before updating onetime.
  No new flag or migration. Authenticated creators with posts enabled get
  templates and upload eligibility from `GET /api/v1/posts/studio`. Additional
  clips imported in the editor stay local. **Use in post** uploads the export through the
  existing video checks and moderation. It does not publish the post.

To test, combine an IronVane gameplay MP4 and a still, trim and reorder
them, then export both the build and the Promote thin.ly version.
Check each closing QR destination and run the integration suite below
with `IRONVANE_VIDEO_DIR` set to the directory of exported MP4s.

### Made for you

In New post, newly selected JPEG, PNG and WebP photos and single MP4s
upload as usual. Once all are ready, the composer suggests five alternate
looks for the selected photo and renders a short video in the browser.
Suggestions start collapsed and leave the original selected. Caption
generation uses one AI run only on request. If the creator keeps typing
before the response arrives, the suggestion appears separately.
Held, failed and existing attached assets are not used. Selecting several
files including an MP4 at once instead makes a local-only timeline:
no individual source is uploaded. Choose **Use video** to upload the
result or download it locally. Publication is always a separate action.

- The first suggestion is a recommendation, not an automatic edit. Game
  and artwork hints favor Prism, food favors Golden, and portraits favor
  Film. Local color and light prioritize Noir, Golden or Vivid otherwise.
  Post looks keep the original composition; adjust framing separately.
- Choose a look, adjust strength, and drag the divider in **Compare**.
  **Save before & after** makes a labeled split image for sharing.
  Native sharing, when available, is opt-in. Neither action replaces the
  original or publishes it. **Use this photo** and regular downloads
  produce only the edited image, without a divider or branding.
- Brightness, color, contrast, framing and clip selection use small local
  samples. No face generation, identity detection or new AWS analysis.
  When enabled, the existing alt-text request also returns an optional
  subject category per ready photo. No extra AI run is needed. Moderation
  labels are not creative inputs.
- The editor uses the creator's display name, preserving input order and
  source audio. An automatic closing QR is only included for published
  public profiles. The timeline can be changed in Studio before upload.
- Replacements are new media, subject to the same approval and upload
  limits. Restore originals before saving. Saving retains the chosen
  media, not the local undo history. Dismissing stops a pending render.
- The profile camera separately previews supported pictures locally
  before sending only the chosen version through the avatar uploader.
  Other formats follow their existing uploader without Studio previews.

#### Why five looks?

The [2017 Instagram ranking](https://www.digitaltrends.com/social-media/instagrams-2017-trends-list/)
listed Clarendon, Gingham, Juno, Lark and Moon. Instagram has since
[expanded its range](https://about.fb.com/news/2023/11/new-ways-to-create-content-on-instagram/).
[VSCO's 2023 usage data](https://vsco.co/vsco/journal/vsco-snapshot-2023)
favored film and lighting adjustments. These are platform snapshots,
not a current cross-platform ranking. [VSCO](https://www.vsco.co/learn/vsco-for-free)
also offers photo-specific suggestions and adjustable presets.

The design goal is to reduce browsing and make differences obvious on
the creator's own photo. The previous two suggestions relied on similar
tonal corrections. The five new treatments cover cool saturation, faded
film, warmth, monochrome and a graphic blue/coral palette inspired by
[Pinterest's color trends](https://newsroom.pinterest.com/news/from-cool-blue-to-persimmon-meet-the-2026-pinterest-palette/).
Show them together with the original, then let the creator share the
transformation without having to publish the draft.

To repeat the integration tests, put only exported MP4s in a directory
and set `STUDIO_PHOTO` to the downloaded enhanced WebP:

    IRONVANE_VIDEO_DIR=/path/to/exports STUDIO_PHOTO=/path/to/look.webp bundle exec rspec spec/requests/api/v1/{media,video_posts}_spec.rb

## Production rollout

1. Leave MEDIA_VIDEO_UPLOADS_ENABLED unset. Deploy the migration, backend,
   worker and onetime together. Existing photos and avatars need no changes.
2. On native EB, look for "ready for webapp" in the deployment log on
   every instance (see below). For the application-level check, run as
   the worker user with the production bundle and a harmless local MP4:

       export PATH="/opt/thinly-video/current:$PATH"
       VIDEO_FILE=/path/to/sample.mp4 bundle exec rails thinly:videos:check

3. Verify Sidekiq consumes the video queue (one job per process), enough
   temporary disk and RAM, and monitor queue age and retries. Verify S3 CORS
   permits the existing signed PUT headers, and delivery supports MP4,
   Range requests and signed private reads. Test playback, moderation,
   escalation, deletion and audience changes in staging before enabling.
4. Set MEDIA_VIDEO_UPLOADS_ENABLED=true on web and workers only after these
   checks and reviewer staffing. MEDIA_UPLOADS_ENABLED, pilot readiness and
   creator eligibility still apply. Creator Launch excludes its reviewer.
   Switching video off stops admission, processing and new approvals, not
   playback of released posts. Outstanding jobs may need retry after a pause.

## Elastic Beanstalk video tools

Amazon Linux 2023 application deployments, including replacement instances,
run `.platform/hooks/predeploy/00_ffmpeg.sh` before stopping Sidekiq. This
does not depend on the Dockerfile or enable video intake. Clean instances
need access to the Amazon Linux repositories and outbound HTTPS to GitHub
Releases and its asset redirects. Allow space for the archive and both the
old and new binaries during updates (about 800 MiB plus job scratch space).

The hook verifies the pinned archive and both executables, then tests a
synthetic MP4, ffprobe, frame extraction and WebP conversion as `webapp`.
Only a passing pair is activated. Repeat deployments recheck the local pair
without downloading it again. A failed check aborts deployment. Sidekiq
uses `/opt/thinly-video/current`; interactive shells need the PATH above.
After repairing a prerequisite, redeploy the application, not just its settings.

For updates, check [FFmpeg security releases](https://ffmpeg.org/security.html)
and select a retained month-end GPL build from
[FFmpeg-Builds](https://github.com/FFmpeg-Builds/FFmpeg-Builds#release-retention-policy).
Daily builds expire quickly; refresh the November 2026 pin before November
2028 and sooner for security fixes. Verify both Linux archives against the
release checksums, then update the tag, version, series and SHA-256 pins
(archive, extracted ffmpeg and ffprobe per architecture). Test from the repo
root with Docker on each target:

    DOCKER_DEFAULT_PLATFORM=linux/amd64 bash deploy/creator-media/test_ffmpeg.sh
    DOCKER_DEFAULT_PLATFORM=linux/arm64 bash deploy/creator-media/test_ffmpeg.sh

## Processing and review

FFmpeg generates a fast-start MP4 (H.264, AAC if audio is present, up to
1280 px and 30 fps). WebP posters, grid and placeholders come from the
transcode. Approximately one frame every two seconds goes through the
configured image checks, up to 45 checks per provider per attempt. This is
not continuous video or audio moderation. In Creator Launch mode, eligible
creators can publish once every sample passes the configured Rekognition
checks. A draft stays private until the creator publishes it. A flag on
any sample holds the whole clip for review. Missing or failed scans block
release. Other production modes still require review for every clip.
A safety signal follows the existing incident workflow.

Review held clips in Admin Reports with an eligible, independent account.
Open the short-lived private preview, watch the whole clip including sound,
then allow, remove or escalate. The UI checks playback coverage. A review
token only proves preview access. Follow the incident runbook
for suspected abuse; escalation preserves the original, not a sampled still.

## Client contract

Check video_uploads_enabled. POST /api/v1/media with content_type video/mp4
and byte_size. PUT the raw file to the returned URL with the supplied
headers (never forward API credentials). POST /api/v1/media/:id/complete.
Poll GET /api/v1/media/:id. Save a draft via POST /api/v1/posts with the
single ID in photo_ids; wait for ready before scheduling or publishing.
Held is not approval. The creator sees urls.playback only when ready.
Unlocked post JSON has kind, video_url and duration_ms on photos[0]; src
is the poster. The public grid carries video_duration_ms, not the movie.

Video plays count starts, including muted autoplay. Completions count ended
playbacks with at least 95% played. These are best-effort client events, not
proof of viewing. The server excludes the owner and known bots, checks access
and uses Redis to deduplicate each playback ID. The creator sees daily counts
aggregated per post, separate from post views.

Run the optional local integration suite with:

    IRONVANE_VIDEO_DIR=../ironvane/previews bundle exec rspec spec/requests/api/v1/video_posts_spec.rb
