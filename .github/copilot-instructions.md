# thin.ly Development Guide for AI Agents

## Project Overview
**thin.ly** is a Rails 7.2 API-only URL shortener with QR code generation, link-in-bio pages, and analytics. Core features: Devise JWT auth, Sidekiq background jobs, Stripe subscriptions, GitHub Pages publishing.

## Architecture & Key Patterns

### Unique Identifier System (Sqids)
- Links and BrandPages use **Sqids** (not UUIDs) for short, collision-resistant lookup codes
- Two separate services: `SqidsService` (links) and `PagesSqidsService` (brand pages)
- Pattern: Models call `update_lookup_code` after creation to encode `[user_id, record_id]`
- Access via singleton: `SqidsService.instance.generate(link_id, user_id)` → 7-char code
- See [app/models/link.rb](app/models/link.rb#L89) and [app/services/sqids_service.rb](app/services/sqids_service.rb)

### Asynchronous Job Architecture (Sidekiq)
Critical jobs run async to avoid blocking requests:
- **ClickJob**: Logs click analytics with CloudFront headers (geolocation, device detection)
- **QrCodeGeneratorJob**: Auto-generates QR codes on link creation
- **PublishJob/UnpublishJob**: Publishes BrandPages to GitHub Pages via Octokit
- **LinkScannerJob**: Scans URLs with Google Safe Browsing API

Test configuration: Sidekiq uses inline mode (`Sidekiq::Testing.inline!` in [spec/rails_helper.rb](spec/rails_helper.rb#L48))

### API Rate Limiting (Plan-based)
- Uses `Plan` model with counter columns (links, qr_codes, brand_pages)
- Check before expensive operations: `check_api_limit` in [app/controllers/application_controller.rb](app/controllers/application_controller.rb#L11)
- Tracks via `ApiRequest` polymorphic association: `api_requests.create(logable: @link)`
- Limits reset based on 30-day rolling window (e.g., `links_created_within_last_30_days`)

### Counter Caches
- `Link.clicks_count`: Updated via `belongs_to :link, counter_cache: true` in Click model
- Use for performance in sorting: `scope :by_clicks_desc, -> { order(clicks_count: :desc) }`
- No manual counter updates needed; Rails handles them atomically

### BrandPage Publishing (GitHub Pages)
- **Draft/Published pattern**: BrandPages have `published_version_id` pointing to published copy
- `publish!` creates/updates published version, then enqueues `PublishJob`
- `GithubPagesPublisher` service renders Rails templates to static HTML and pushes to GitHub
- Published URL: `https://#{page_subdomain}.#{ENV['GITHUB_PAGES_DOMAIN']}`
- See [app/models/brand_page.rb](app/models/brand_page.rb#L68-L95) and [app/services/github_pages_publisher.rb](app/services/github_pages_publisher.rb)

## Developer Workflows

### Running the Application
```bash
# Development server (Puma)
bin/rails server

# Sidekiq worker (required for background jobs)
bin/sidekiq

# Rails console
bin/rails console

# Database migrations
bin/rails db:migrate
```

### Testing (RSpec)
```bash
# Run all specs
bin/rspec

# Run specific file
bin/rspec spec/models/link_spec.rb

# Run with coverage
COVERAGE=true bin/rspec
```

Test setup: FactoryBot factories in [spec/factories/](spec/factories/), Devise test helpers included in [spec/rails_helper.rb](spec/rails_helper.rb#L43-L44)

### Key Commands
```bash
# Generate annotated model schema comments
bin/rails annotate

# Security audit
bin/brakeman

# Code linting
bin/rubocop
```

## Configuration & Environment

### Required ENV Variables (via Figaro)
Define in `config/application.yml` (gitignored):
- `DEV_HOST`: Base URL for shortened links (e.g., `https://thin.ly`)
- `SECRET_KEY_BASE`: JWT signing key (used by devise-jwt)
- `DATABASE_URL`: PostgreSQL connection string (production)
- `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `S3_BUCKET`: CarrierWave S3 uploads
- `STRIPE_SECRET_KEY`: Stripe API key for subscriptions
- `GITHUB_TOKEN`: Personal access token for GitHub Pages publishing
- `GITHUB_PAGES_DOMAIN`: Domain for published pages (e.g., `thin.ly`)
- `OPENAI_ACCESS_TOKEN`: Optional, for AI features

### Database: PostgreSQL
- Development/test use `storage/development.sqlite3` (check [config/database.yml](config/database.yml))
- Production requires PostgreSQL (ActiveRecord 7.2 with jsonb support)

### CORS Configuration
- Defined in [config/initializers/cors.rb](config/initializers/cors.rb)
- Allows localhost:3000/4000, DEV_HOST, and *.elasticbeanstalk.com
- Exposes JWT headers: `access-token`, `expiry`, `token-type`, `Authorization`

## Project-Specific Conventions

### Controller Structure
- Namespaced under `Api::V1` ([app/controllers/api/v1/](app/controllers/api/v1/))
- All inherit from `ApplicationController` with `protect_from_forgery with: :null_session`
- Use `before_action :authenticate_user!` (Devise) and `check_api_limit` guards
- Jbuilder views for JSON responses (e.g., [app/views/api/v1/links/](app/views/api/v1/links/))

### Service Objects
- Stateless services in [app/services/](app/services/)
- Pattern: Initialize with dependencies, expose single public method
- Example: `Shortener.new(url, user_id).generate_short_link`
- Singletons for shared state: `SqidsService.instance` (thread-safe via Mutex)

### Model Scopes & Sorting
- Links support dynamic sorting via params: `apply_sorting(@links, params[:sort_by], params[:order])`
- Predefined scopes: `by_created_desc`, `by_clicks_desc`, `by_last_clicked_desc`
- Click model has extensive filtering scopes: `.mobile`, `.desktop`, `.qr_scans`, `.by_country(name)`

### Analytics Implementation
- CloudFront headers extracted in controller: `extract_cloudfront_headers` → passed to ClickJob
- No external IP geolocation API (removed ipapi.co); uses CloudFront viewer headers
- User-Agent parsing in ClickJob detects browser, OS, device type, and bots (12 bot patterns)
- Analytics endpoint: `GET /api/v1/links/:lookup_code/analytics?start_date=YYYY-MM-DD&end_date=YYYY-MM-DD`

### Routing Patterns
- Short URL resolution: `GET /:lookup_code` → `LinksController#lookup_code` (7-char constraint)
- Nested resources: `brand_pages/:lookup_code/resources` for managing page links/QR codes
- SPA catch-all: `match "*ui", to: "static#ui"` (HTML requests not under /api/)

## Anti-Patterns to Avoid
- **Don't** call background jobs synchronously in production (breaks async benefits)
- **Don't** bypass `check_api_limit` on resource creation endpoints
- **Don't** manually update counter caches; use Rails' `counter_cache: true`
- **Don't** hardcode storage backends in uploaders; respect global CarrierWave config
- **Don't** use `rest-client` for IP geolocation (removed to eliminate rate limits)

## Additional Resources
- Analytics implementation details: [ANALYTICS_IMPLEMENTATION.md](ANALYTICS_IMPLEMENTATION.md)
- QR code generation: [AUTOMATIC_QR_CODE_GENERATION.md](AUTOMATIC_QR_CODE_GENERATION.md)
- CloudFront setup: [docs/CLOUDFRONT_SETUP.md](docs/CLOUDFRONT_SETUP.md)
- Counter cache patterns: [docs/counter_cache_article_part1.md](docs/counter_cache_article_part1.md)
