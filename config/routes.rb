require "sidekiq/web"
require "sidekiq/cron/web"

Rails.application.routes.draw do
  # A customer's own short domain (go.yourbrand.com) serves that customer's
  # short links and nothing else — no app, no API, no sign-in. It comes first
  # so no other route can answer on such a host. See CUSTOM_DOMAINS.md.
  constraints(->(req) { CustomDomain.serves?(req.host) }) do
    get "/.well-known/thinly-domain", to: "custom_domain_hosts#check", format: false
    match "/", to: "custom_domain_hosts#root", via: :all, as: :custom_domain_root
    get "/:lookup_code" => "api/v1/links#lookup_code", as: :custom_domain_link, constraints: { lookup_code: /[a-zA-Z0-9]{7}/ }
    match "*path", to: "custom_domain_hosts#not_found", via: :all, as: :custom_domain_not_found, format: false
  end

  devise_for :users, defaults: { format: :json }, path: "users", controllers: {
    sessions: "users/sessions",
    registrations: "users/registrations",
    passwords: "users/passwords"
  }
  devise_scope :user do
    post "users/auth/google", to: "users/google_auth#create", defaults: { format: :json }
  end
  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html
  mount Sidekiq::Web => "/sidekiq" if Rails.env.development?

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check
  # Whether background jobs are keeping up (JobsCheck): 503 when Sidekiq has
  # stopped running them or a scheduled post is late. For an uptime monitor.
  get "up/jobs" => "jobs_health#show", as: :jobs_health_check, format: false

  # Render dynamic PWA files from app/views/pwa/*
  get "service-worker" => "rails/pwa#service_worker", as: :pwa_service_worker
  get "manifest" => "rails/pwa#manifest", as: :pwa_manifest

  # Defines the root path route ("/")
  # root "posts#index"

  namespace :api, defaults: { format: :json } do
    # LevelCode editor update feed (Code-OSS contract): GET /api/update/:target/:quality/:commit
    # → 204 up-to-date (default) or 200 update JSON. Public, no auth. Kept a sibling of the namespaces
    # so it matches before the "*path" catch-all; the /api/ prefix keeps it off the SPA HTML funnel.
    get "update/:target/:quality/:commit", to: "updates#show", constraints: { commit: %r{[^/]+} }

    namespace :v1 do
      # Own domains for short links (go.yourbrand.com) — CUSTOM_DOMAINS.md.
      resources :custom_domains, only: %i[index create update destroy] do
        member do
          post :check
          post :apply
        end
      end

      resources :links, only: %i[index show create update destroy], param: :lookup_code do
        collection do
          get :search

          scope :governance, as: :governance, controller: "link_governance" do
            post :pause_all
          end
        end
        member do
          get :analytics

          # Governance sub-endpoints on each link
          scope :governance, as: :governance, controller: "link_governance" do
            patch :transition
            patch :destination
            get :audit_log
            get :destination_history
          end
        end
        resources :routing_rules, only: %i[index show create update destroy]
      end

      # Guided campaigns: plan a budget, launch tracked links per channel,
      # then read back what each dollar bought.
      get  "campaign_catalog",       to: "campaign_plans#catalog"
      post "campaign_plans/preview", to: "campaign_plans#preview"   # public: brief in, plan out, nothing saved

      resources :campaigns, only: %i[index show create update destroy] do
        collection do
          post :plan     # brief -> plan (not saved)
          post :copy     # plan -> plan with AI-written copy
          post :launch   # brief + plan -> live campaign, channels, tracked links
        end
        member do
          post :pause
          post :resume
          get  :report
          post :debrief
          put  :pixels
        end
        resources :channels, only: %i[create update destroy], controller: "campaign_channels" do
          member do
            post :links
          end
        end
        resources :spends, only: %i[index create destroy], controller: "campaign_spends"
      end

      # Retargeting pixels and credentials for the API / MCP / browser extension.
      resources :pixels, only: %i[index create update destroy]

      # The sales cockpit (sales and admin roles only).
      get  "sales/cockpit",  to: "sales#cockpit"
      post "sales/contacts", to: "sales#contact"
      resources :api_keys, only: %i[index create destroy]

      # Conversions. `track` is the public browser beacon used by /t.js and must
      # be declared before the resource so it is not read as an id.
      match "conversions/track", to: "conversions#track_preflight", via: [ :options ]
      post  "conversions/track", to: "conversions#track"
      resources :conversions, only: %i[index create]

      resources :qr_codes, only: %i[index create show destroy]

      # User profile and avatar management
      resource :user, only: %i[show update] do
        # Avatar routes without format constraints to allow multipart/form-data
        patch :avatar, action: :update_avatar, defaults: { format: nil }
        delete :avatar, action: :destroy_avatar, defaults: { format: nil }
      end

      # Owner's public @handle profile (link-in-bio). Singular resource — the
      # current user has exactly one profile.
      resource :profile, only: %i[show update], controller: "profiles" do
        delete "photos/:id", to: "profile_photos#destroy", constraints: { id: /\d+/ }
        post :publish
        # The cover photo across the top of the page: { media_id } of an uploaded photo.
        put :cover, action: :update_cover
        delete :cover, action: :destroy_cover
      end
      get "handles/check", to: "profiles#check_handle"
      resources :brand_claims, only: %i[index create destroy] do
        post :verify, on: :member
      end

      # Owner curation of which governed links appear on the profile.
      get   "profile/links", to: "profile_links#index"
      patch "profile/links", to: "profile_links#update"

      # thin.ly Support, the creator's side: connect Stripe, set up the page,
      # see who supported and which link or channel brought them.
      get   "support",                 to: "creator_support#show"
      patch "support",                 to: "creator_support#update"
      post  "support/connect",         to: "creator_support#connect"
      post  "support/connect/refresh", to: "creator_support#refresh_connect"
      get   "support/supporters",      to: "creator_support#supporters"
      patch "support/supporters/:id",  to: "creator_support#update_supporter"

      resources :shop_listings, only: %i[index create update] do
        post :checkout, on: :member, controller: "shop_orders"
        get :report, on: :collection, controller: "shop_channels"
        post "channels", to: "shop_channels#create"
        get "channels/:code/qr", to: "shop_channels#qr"
      end
      resources :shop_orders, only: %i[index update] do
        get :confirm, on: :collection
        get :download, on: :member
      end

      # Public, by-handle profile (no auth; privacy-enforced). Handles may
      # contain dots, so the greedy constraint keeps "sergii.demianchuk" intact.
      get "profiles/:handle/qr", to: "public_profiles#qr", constraints: { handle: /[a-z0-9_.\-]+/i }
      # thin.ly Support, the supporter's side: start a payment on a creator's
      # page, and confirm it on the way back from Stripe. No account needed.
      post "profiles/:handle/support",         to: "profile_supports#create",  constraints: { handle: /[a-z0-9_.\-]+/i }
      get  "profiles/:handle/support/confirm", to: "profile_supports#confirm", constraints: { handle: /[a-z0-9_.\-]+/i }
      get  "profiles/:handle/support/supporters", to: "profile_supports#supporters", constraints: { handle: /[a-z0-9_.\-]+/i }
      # Creator pages, phase 2: the grid, one post, a view, a post's QR code,
      # and one highlight — as visitors see them.
      scope "profiles/:handle", constraints: { handle: /[a-z0-9_.\-]+/i, code: /[A-Za-z0-9]+/ } do
        get "photos", to: "profile_photos#index"
        get  "posts",                  to: "public_posts#index",     as: :profile_posts
        get  "posts/:code",            to: "public_posts#show",      as: :profile_post
        post "posts/:code/view",       to: "public_posts#view",      as: :profile_post_view
        post "posts/:code/playback",   to: "public_posts#playback"
        get  "posts/:code/qr",         to: "public_posts#qr",        as: :profile_post_qr
        get  "posts/:code/share.jpg",  to: "public_posts#share_image", as: :profile_post_share_image, format: false
        get  "highlights/:id",         to: "public_posts#highlight", as: :profile_highlight, constraints: { id: /\d+/ }
        # Phase 4: follow the page; like, save and comment on its posts.
        post   "follow",                   to: "follows#create",              as: :profile_follow
        delete "follow",                   to: "follows#destroy"
        post   "posts/:code/like",         to: "post_engagement#like",        as: :profile_post_like
        delete "posts/:code/like",         to: "post_engagement#unlike"
        post   "posts/:code/save",         to: "post_engagement#save_post",   as: :profile_post_save
        delete "posts/:code/save",         to: "post_engagement#unsave_post"
        get    "posts/:code/comments",     to: "post_comments#index",         as: :profile_post_comments
        post   "posts/:code/comments",     to: "post_comments#create"
        get    "posts/:code/comments/:id", to: "post_comments#show",          as: :profile_post_comment, constraints: { id: /\d+/ }
        get    "posts/:code/comments/:id/replies", to: "post_comments#replies", as: :profile_post_comment_replies, constraints: { id: /\d+/ }
      end
      get "profiles/:handle", to: "public_profiles#show", constraints: { handle: /[a-z0-9_.\-]+/i }
      delete "comments/:id", to: "comments#destroy", constraints: { id: /\d+/ }
      post   "comments/:id/approve", to: "comments#approve", constraints: { id: /\d+/ }
      # The owner's followers, and the comments their hidden words held; a
      # person's following feed and saved posts.
      get "profile/followers", to: "follows#followers"
      get "profile/held_comments", to: "held_comments#index"
      get "feed",              to: "feed#index"
      get "saved",             to: "saved#index"
      # Phase 6 begun: search for creators and #tags, and a tag's page.
      get "search",            to: "discovery#search"
      get "tags/:name",        to: "discovery#tag", constraints: { name: %r{[^/]+} }, format: false

      # The creator's own posts and highlights (studio).
      resources :posts, only: %i[index show create update destroy] do
        collection do
          get :studio
          get :lookup
          get :calendar
          post :describe
          post :caption
        end
      end
      resources :collections, only: %i[index create update destroy] do
        collection { post :reorder }
      end

      # Memberships (creator pages, phase 3): the creator's tiers and members,
      # joining from a page, and the memberships someone holds.
      resources :membership_tiers, only: %i[index create update destroy] do
        collection { post :reorder }
      end
      get "members", to: "creator_members#index"
      post "profiles/:handle/memberships",         to: "profile_memberships#create",  constraints: { handle: /[a-z0-9_.\-]+/i }
      get  "profiles/:handle/memberships/confirm", to: "profile_memberships#confirm", constraints: { handle: /[a-z0-9_.\-]+/i }
      scope "my", as: "my" do
        resources :memberships, only: %i[index update], controller: "my_memberships" do
          member { post :portal }
        end
      end

      resources :subscriptions, only: %i[index create destroy]

      resources :brand_pages, param: :lookup_code do
        collection do
          post :generate
          post :preview
          get :analytics
        end

        member do
          post :publish
          post :unpublish
        end

        # Nested resources for managing resources (links, qr_codes, etc) on brand pages
        scope module: :brand_pages do
          resources :resources, param: :id do
            collection do
              patch :reorder
            end
          end
        end
      end

      # Stripe events on creators' connected accounts (thin.ly Support). Its own
      # controller and its own signing secret; declared before the platform
      # webhook so it can never be shadowed by it.
      post "webhooks/connect", to: "connect_webhooks#create"

      resources :webhooks, only: %i[create]

      resources :billings, only: %i[create]
      get "billing", to: "billings#show"
      get   "email_preferences", to: "email_preferences#show"
      patch "email_preferences", to: "email_preferences#update"
      get  "referrals",            to: "referrals#show"
      get  "today",                to: "today#show"
      get  "getting_started",      to: "getting_started#show"
      post "getting_started/hide", to: "getting_started#hide"

      # Changing or ending a plan inside thin.ly (offers before a cancellation).
      get  "subscription/cancel_options", to: "subscription_changes#options"
      post "subscription/save",           to: "subscription_changes#save"
      post "subscription/cancel",         to: "subscription_changes#cancel"
      post "subscription/keep",           to: "subscription_changes#keep"
      post "subscription/resume",         to: "subscription_changes#resume"
      post "subscription/annual",         to: "subscription_changes#annual"

      resources "checkouts", only: %i[create]
      get "checkouts/success", to: "checkouts#success"
      get "checkouts/cancel", to: "checkouts#cancel"

      get "/current_user", to: "current_user#index"

      # Presigned direct-to-S3 image uploads
      post "/uploads/presign", to: "uploads#presign"
      # Development and test only (UploadStorage.local?): S3's presigned PUT stand-in.
      put "uploads/local/:token", to: "uploads#local_upload", constraints: { token: %r{[^/]+} }, format: false

      # Aggregate analytics across the current user's links
      get "/analytics/clicks_timeline", to: "analytics#clicks_timeline"

      # Track page views
      match "/track/view", to: "track#cors_preflight", via: [ :options ]
      post "/track/view", to: "track#view"

      # Page views analytics
      resources :page_views, only: [ :index ] do
        collection do
          get :by_brand_page
        end
      end

      # ---- Creator pages, phase 1 (CREATOR_PAGES.md) ----
      # Fan accounts: sign in or up with an emailed code, no password.
      post "fans/sign_in_link",   to: "fan_sessions#create_link"
      post "fans/sign_in",        to: "fan_sessions#create"
      get  "fan/home",            to: "fan#home"
      post "fan/become_creator",  to: "fan#become_creator"
      # "Anna supported you" and, from phase 4, follows, likes and comments.
      get  "notifications",        to: "notifications#index"
      get  "notifications/unread", to: "notifications#unread"
      post "notifications/read",   to: "notifications#read"
      # Trust and safety.
      post "reports",             to: "reports#create"
      resources :blocks, only: %i[index create destroy]
      namespace :admin do
        resources :brand_claims, only: %i[index update]
        resources :reports, only: %i[index update]
        resources :held_photos, only: %i[index show update]
        get "web_vitals", to: "web_vitals#index"
      end
      # Page speed from real visits to creator pages (CREATOR_PAGES.md §12).
      post "vitals", to: "web_vitals#create"
      # Photos: upload the original, then the sizes are made in the background.
      resources :media, only: %i[create show update destroy] do
        member { post :complete }
      end
      # Development and test only (MediaStorage::Local): S3's presigned PUT stand-in.
      put "media/uploads/:token", to: "media#local_upload", constraints: { token: %r{[^/]+} }, format: false
    end

    # ---- LevelCode Cloud (Levelcode) — isolated namespace (SPEC §3). Sibling of :v1. ----
    # Paths: /api/levelcode/v1/*  ·  controllers Api::Levelcode::V1::*
    namespace :levelcode do
      namespace :v1 do
        # Auth (SPEC §2, §3)
        post  "auth/callback",        to: "auth#callback"       # levelcode.ai server -> mint (service-token)
        post  "auth/email/request",   to: "auth#email_request"  # passwordless OTP: send code
        post  "auth/email/verify",    to: "auth#email_verify"   # passwordless OTP: verify code -> mint
        match "auth/login",           to: "auth#login", via: %i[get post]
        post  "auth/signup",          to: "auth#signup"
        post  "auth/exchange",        to: "auth#exchange"   # PKCE one-time code -> tokens
        post  "auth/refresh",         to: "auth#refresh"
        post  "auth/signout",         to: "auth#signout"
        post  "auth/web_handoff",     to: "auth#web_handoff"    # editor token -> one-time browser sign-in URL

        # Billing + account (SPEC §3, §6)
        get   "pricing",         to: "pricing#index"
        get   "web_editor",      to: "web_editor#show"     # is there a web edition of the editor, and where (public)
        resources :checkouts,    only: %i[create]
        resources :billings,     only: %i[create]
        # Events from LevelCode's own Stripe account, after the split (StripeAccounts).
        post  "stripe_webhooks",  to: "stripe_webhooks#create"
        get   "account/profile",  to: "account#profile"
        get   "account/usage",    to: "account#usage"
        get   "account/activity", to: "account#activity"   # GitHub-style contribution heatmap data
        get   "account/models",   to: "account#models"     # plan model roster + credits + turns-left
        post  "feedback",         to: "feedback#create"    # editor thumbs up/down -> per-model signal

        # Admin dashboard (role: admin only)
        get   "admin/summary",    to: "admin#summary"
        get   "admin/users",      to: "admin#users"
        get   "admin/referrals",  to: "admin#referrals"  # clicks -> signups -> paid, per channel

        # AI gateway (SPEC §4). The editor routes gateway traffic through its
        # OpenAI-compatible adapter, which POSTs to `<base>/chat/completions`
        # (base = …/api/levelcode/v1/ai). Expose that path so the request lands on
        # this bearer-authed API controller instead of falling through to the
        # HTML catch-all. `ai/chat` kept as an alias for the SPEC/tests.
        post  "ai/chat/completions", to: "ai#chat"
        post  "ai/chat",             to: "ai#chat"
        # Web access for the agent's web_search / web_fetch tools (levelcode docs/WEB-SEARCH.md).
        post  "ai/web/search",       to: "ai_web#search"
        post  "ai/web/fetch",        to: "ai_web#fetch"
      end
    end
  end

  # namespace :stripe do
  #   post "webhooks", to: "stripe/webhooks#create"
  # end

  # ---- LevelCode Cloud account app (onetime SPA, served at /ai/* by static#ui) ----
  # Only the server-side flows the SPA delegates to live here: OAuth redirect +
  # callback (server-side code exchange), and the session-establishing / Stripe
  # writes (CSRF-protected via Levelcode::WebController). MUST be declared BEFORE the
  # "*ui" catch-all so they resolve to the controller; GET /ai, /ai/login,
  # /ai/pricing, /ai/account fall through to static#ui (the levelcode shell).
  scope "ai", module: "levelcode", as: "ai" do
    get   "auth/oauth/:provider", to: "web#oauth_start",    as: :auth_oauth
    get   "auth/callback",        to: "web#oauth_callback", as: :auth_callback
    get   "auth/handoff",         to: "web#handoff",        as: :auth_handoff  # editor->browser SSO: redeem code -> session

    post  "auth/email",           to: "web#email_request",  as: :auth_email
    post  "auth/verify",          to: "web#email_verify",   as: :auth_verify
    post  "authorize_editor",     to: "web#authorize_editor", as: :authorize_editor  # browser session -> PKCE-bound editor code
    post  "checkout",             to: "web#checkout",        as: :checkout
    post  "billing",              to: "web#billing",         as: :billing
    match "signout",              to: "web#signout",         as: :signout, via: %i[delete post]
    get   "csrf",                 to: "web#csrf",            as: :csrf
  end

  # Model Context Protocol endpoint (Streamable HTTP, stateless). Lets AI agents
  # create links, plan and launch campaigns and read results with an API key.
  match "/mcp", to: "mcp#handle", via: %i[get post delete]

  get  "/shop/download", to: "guest_downloads#show"
  post "/shop/download", to: "guest_downloads#create"
  post "/shop/download/resend", to: "guest_downloads#resend"

  # The unsubscribe link in the weekly results email (works without signing in).
  get  "/email/unsubscribe/:token", to: "email_unsubscribes#show", as: :email_unsubscribe, constraints: { token: %r{[^/]+} }
  post "/email/unsubscribe/:token", to: "email_unsubscribes#create", constraints: { token: %r{[^/]+} }
  # Stopping members-only post emails from the link in one (no sign-in).
  get  "/members/emails/:token", to: "member_emails#show", as: :member_emails, constraints: { token: %r{[^/]+} }
  post "/members/emails/:token", to: "member_emails#create", constraints: { token: %r{[^/]+} }
  # The stop link in the email about comments and replies (phase 4).
  get  "/email/comments/:token", to: "comment_emails#show", as: :comment_emails, constraints: { token: %r{[^/]+} }
  post "/email/comments/:token", to: "comment_emails#create", constraints: { token: %r{[^/]+} }

  # Conversion-tracking snippet customers install on their own sites.
  get "/t.js", to: "tracking#script", format: false

  # Photos from the local folder, where there's no CDN (MediaStorage::Local).
  unless Rails.env.production?
    get "/media-dev/*key", to: "media_dev#show", format: false, constraints: { key: %r{(public|private)/[a-z0-9]+/([a-z0-9]+\.webp|playback\.mp4)} }
  end

  get "/unsafe-link", to: "static#unsafe_link", as: :unsafe_link
  get "/link-not-found", to: "static#link_not_found", as: :link_not_found
  # The link-shortener lookup only applies on thin.ly hosts. levelcode.ai is the
  # account app (not a shortener), so a 7-char bare path there (e.g. /pricing)
  # must fall through to static#ui — which redirects it into the /ai app — instead
  # of resolving as a short code.
  # Levelcode::Hosts is the same answer static#ui acts on, so routing and dispatch cannot disagree.
  constraints(->(req) { !Levelcode::Hosts.current.include?(req.host) }) do
    get "/:lookup_code" => "api/v1/links#lookup_code", as: :lookup_code, constraints: { lookup_code: /[a-zA-Z0-9]{7}/ }
  end
  # A creator's page. Handles can contain dots, and sign-up makes many that do
  # (first.last@… gets first.last). Without format: false, Rails reads
  # /@first.last as "@first" in the format "last", and answers 404.
  get "/@:handle", to: "static#ui", format: false, constraints: { handle: %r{[^/]+} }
  # Creators' posts (/@handle/p/<code>) and #tag pages (/tags/<name>, and a
  # post opened from one) also answer a bare "Accept: */*", as creator pages
  # do: link-preview crawlers (Facebook and WhatsApp, Slack, X) ask that way,
  # and must get the page with its preview tags, not a 404.
  match "*ui", to: "static#ui", via: :get, constraints: lambda { |request|
    !request.path.start_with?("/api/") &&
      (request.format.html? || (request.path.start_with?("/@", "/tags/") && request.format == Mime::ALL))
  }
  match "*path", to: "static#not_found", via: :all

  root "static#ui"
end
