# Native video posts

One MP4 per post, not mixed with photos. No video covers or imports by URL.
Limit: 100 MiB, 90 seconds, H.264 or HEVC, one video stream and optionally
one audio stream, up to 4096 x 2160 pixels (or portrait). Ten video upload
attempts per creator per hour within the existing media limit.

## Production rollout

1. Leave MEDIA_VIDEO_UPLOADS_ENABLED unset. Deploy the migration, backend,
   worker and onetime together. Existing photos and avatars need no changes.
2. Provision patched FFmpeg and ffprobe on every worker, including new EB
   instances (the Dockerfile is not used by native EB). Require libx264,
   AAC and PNG encoding and ImageMagick with WebP. Run as the worker user
   with a harmless, local sample, no customer data:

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

## Processing and review

FFmpeg generates a fast-start MP4 (H.264, AAC if audio is present, up to
1280 px and 30 fps). WebP posters, grid and placeholders come from the
transcode. Approximately one frame every two seconds goes through the
configured image checks, up to 45 checks per provider per attempt. This is
not continuous video or audio moderation. Production clips stay held even
if all samples pass. A safety signal follows the existing incident workflow.

Review in Admin Reports with an eligible, independent account. Open the
short-lived private preview, review the whole clip including sound, then
allow, remove or escalate. The UI checks playback coverage; a server review
token proves preview access, not human attention. Follow the incident runbook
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
