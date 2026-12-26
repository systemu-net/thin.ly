# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_25_000001) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"
  enable_extension "pg_trgm"

  create_table "account_events", force: :cascade do |t|
    t.bigint "user_id"
    t.string "name", null: false
    t.integer "mrr_delta_cents", default: 0, null: false
    t.integer "mrr_after_cents", default: 0, null: false
    t.jsonb "properties", default: {}, null: false
    t.datetime "occurred_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["name", "occurred_at"], name: "index_account_events_on_name_and_occurred_at"
    t.index ["user_id", "occurred_at"], name: "index_account_events_on_user_id_and_occurred_at"
    t.index ["user_id"], name: "index_account_events_on_user_id"
  end

  create_table "api_keys", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "name", null: false
    t.string "token_digest", null: false
    t.string "token_hint", null: false
    t.string "access", default: "full", null: false
    t.datetime "last_used_at"
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["token_digest"], name: "index_api_keys_on_token_digest", unique: true
    t.index ["user_id"], name: "index_api_keys_on_user_id"
  end

  create_table "api_requests", force: :cascade do |t|
    t.bigint "plan_id", null: false
    t.string "logable_type", null: false
    t.bigint "logable_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["logable_type", "logable_id"], name: "index_api_requests_on_logable"
    t.index ["plan_id"], name: "index_api_requests_on_plan_id"
  end

  create_table "auth_events", force: :cascade do |t|
    t.bigint "user_id"
    t.string "email"
    t.string "kind", null: false
    t.string "provider"
    t.string "outcome", null: false
    t.string "reason"
    t.string "ip"
    t.string "country"
    t.datetime "created_at", null: false
    t.index ["created_at"], name: "index_auth_events_on_created_at"
    t.index ["email"], name: "index_auth_events_on_email"
    t.index ["outcome"], name: "index_auth_events_on_outcome"
    t.index ["user_id"], name: "index_auth_events_on_user_id"
  end

  create_table "blocks", force: :cascade do |t|
    t.bigint "blocker_id", null: false
    t.bigint "blocked_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["blocked_id"], name: "index_blocks_on_blocked_id"
    t.index ["blocker_id", "blocked_id"], name: "index_blocks_on_blocker_id_and_blocked_id", unique: true
  end

  create_table "brand_claim_events", force: :cascade do |t|
    t.bigint "brand_claim_id", null: false
    t.bigint "actor_id"
    t.string "status", null: false
    t.text "note"
    t.datetime "created_at", null: false
    t.index ["actor_id"], name: "index_brand_claim_events_on_actor_id"
    t.index ["brand_claim_id"], name: "index_brand_claim_events_on_brand_claim_id"
  end

  create_table "brand_claims", force: :cascade do |t|
    t.bigint "profile_id", null: false
    t.string "handle", null: false
    t.string "domain", null: false
    t.string "status", default: "pending_dns", null: false
    t.string "dns_token"
    t.datetime "verified_at"
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "renewal_of_id"
    t.index ["handle"], name: "one_approved_claim_per_brand", unique: true, where: "((status)::text = 'approved'::text)"
    t.index ["profile_id"], name: "index_brand_claims_on_profile_id"
    t.index ["profile_id"], name: "one_approved_brand_per_profile", unique: true, where: "((status)::text = 'approved'::text)"
    t.index ["profile_id"], name: "one_pending_claim_per_profile", unique: true, where: "((status)::text = ANY ((ARRAY['pending_dns'::character varying, 'pending_review'::character varying])::text[]))"
    t.index ["renewal_of_id"], name: "index_brand_claims_on_renewal_of_id"
    t.index ["status", "expires_at"], name: "index_brand_claims_on_status_and_expires_at"
    t.check_constraint "status::text = ANY (ARRAY['pending_dns'::character varying, 'pending_review'::character varying, 'approved'::character varying, 'rejected'::character varying, 'cancelled'::character varying, 'expired'::character varying, 'revoked'::character varying]::text[])", name: "valid_brand_claim_status"
  end

  create_table "brand_pages", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.jsonb "content", default: {}, null: false
    t.datetime "published_at"
    t.bigint "published_version_id"
    t.string "lookup_code", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "title", default: "Untitled", null: false
    t.text "description"
    t.string "published_url"
    t.string "status", default: "DRAFT", null: false
    t.index ["lookup_code"], name: "index_brand_pages_on_lookup_code", unique: true
    t.index ["published_at"], name: "index_brand_pages_on_published_at"
    t.index ["published_version_id"], name: "index_brand_pages_on_published_version_id"
    t.index ["status"], name: "index_brand_pages_on_status"
    t.index ["user_id"], name: "index_brand_pages_on_user_id"
  end

  create_table "campaign_channels", force: :cascade do |t|
    t.bigint "link_campaign_id", null: false
    t.string "key", null: false
    t.string "name", null: false
    t.string "kind", default: "paid", null: false
    t.string "status", default: "planned", null: false
    t.bigint "budget_cents", default: 0, null: false
    t.integer "position", default: 0, null: false
    t.string "utm_source"
    t.string "utm_medium"
    t.jsonb "creative", default: {}, null: false
    t.jsonb "checklist", default: [], null: false
    t.jsonb "targeting", default: [], null: false
    t.jsonb "benchmark", default: {}, null: false
    t.jsonb "forecast", default: {}, null: false
    t.text "rationale"
    t.string "launch_url"
    t.datetime "launched_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["link_campaign_id", "key"], name: "index_campaign_channels_on_link_campaign_id_and_key", unique: true
    t.index ["link_campaign_id", "position"], name: "index_campaign_channels_on_link_campaign_id_and_position"
    t.index ["link_campaign_id"], name: "index_campaign_channels_on_link_campaign_id"
  end

  create_table "campaign_spends", force: :cascade do |t|
    t.bigint "link_campaign_id", null: false
    t.bigint "campaign_channel_id", null: false
    t.bigint "amount_cents", null: false
    t.date "spent_on", null: false
    t.string "note"
    t.string "source", default: "manual", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["campaign_channel_id"], name: "index_campaign_spends_on_campaign_channel_id"
    t.index ["link_campaign_id", "spent_on"], name: "index_campaign_spends_on_link_campaign_id_and_spent_on"
    t.index ["link_campaign_id"], name: "index_campaign_spends_on_link_campaign_id"
  end

  create_table "clicks", force: :cascade do |t|
    t.bigint "link_id", null: false
    t.string "ip_address"
    t.string "user_agent"
    t.string "referrer"
    t.string "country"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "source"
    t.string "city"
    t.string "region"
    t.string "country_name"
    t.string "postal_code"
    t.decimal "latitude", precision: 10, scale: 6
    t.decimal "longitude", precision: 10, scale: 6
    t.string "timezone"
    t.string "device_type"
    t.string "browser"
    t.string "browser_version"
    t.string "os"
    t.string "os_version"
    t.boolean "is_mobile", default: false
    t.boolean "is_tablet", default: false
    t.boolean "is_desktop", default: false
    t.boolean "is_bot", default: false
    t.string "uid"
    t.index ["city"], name: "index_clicks_on_city"
    t.index ["country_name"], name: "index_clicks_on_country_name"
    t.index ["device_type", "created_at"], name: "index_clicks_on_device_and_created"
    t.index ["device_type"], name: "index_clicks_on_device_type"
    t.index ["is_bot"], name: "index_clicks_on_is_bot"
    t.index ["is_mobile"], name: "index_clicks_on_is_mobile"
    t.index ["link_id", "created_at"], name: "index_clicks_on_link_and_created"
    t.index ["link_id"], name: "index_clicks_on_link_id"
    t.index ["region"], name: "index_clicks_on_region"
    t.index ["source"], name: "index_clicks_on_source"
    t.index ["uid"], name: "index_clicks_on_uid", unique: true, where: "(uid IS NOT NULL)"
  end

  create_table "collection_posts", force: :cascade do |t|
    t.bigint "collection_id", null: false
    t.bigint "post_id", null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["collection_id", "position"], name: "index_collection_posts_on_collection_id_and_position"
    t.index ["collection_id", "post_id"], name: "index_collection_posts_on_collection_id_and_post_id", unique: true
    t.index ["post_id"], name: "index_collection_posts_on_post_id"
  end

  create_table "collections", force: :cascade do |t|
    t.bigint "profile_id", null: false
    t.string "title", null: false
    t.bigint "cover_media_asset_id"
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cover_media_asset_id"], name: "index_collections_on_cover_media_asset_id"
    t.index ["profile_id", "position"], name: "index_collections_on_profile_id_and_position"
  end

  create_table "comments", force: :cascade do |t|
    t.bigint "post_id", null: false
    t.bigint "user_id", null: false
    t.bigint "parent_id"
    t.text "body", null: false
    t.string "status", default: "visible", null: false
    t.integer "replies_count", default: 0, null: false
    t.datetime "removed_at"
    t.bigint "removed_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "held_for", default: [], null: false
    t.boolean "held_offensive", default: false, null: false
    t.index ["parent_id", "created_at", "id"], name: "index_comments_on_parent_thread"
    t.index ["post_id", "created_at"], name: "index_comments_held", where: "((status)::text = 'held'::text)"
    t.index ["post_id", "parent_id", "created_at", "id"], name: "index_comments_on_post_thread"
    t.index ["user_id"], name: "index_comments_on_user_id"
  end

  create_table "conversions", force: :cascade do |t|
    t.bigint "link_id", null: false
    t.bigint "link_campaign_id"
    t.bigint "campaign_channel_id"
    t.bigint "click_id"
    t.string "event_name", default: "conversion", null: false
    t.bigint "value_cents", default: 0, null: false
    t.string "currency", default: "USD", null: false
    t.string "external_id"
    t.string "source", default: "pixel", null: false
    t.jsonb "metadata", default: {}, null: false
    t.datetime "occurred_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["campaign_channel_id"], name: "index_conversions_on_campaign_channel_id"
    t.index ["click_id"], name: "index_conversions_on_click_id"
    t.index ["link_campaign_id", "occurred_at"], name: "index_conversions_on_link_campaign_id_and_occurred_at"
    t.index ["link_campaign_id"], name: "index_conversions_on_link_campaign_id"
    t.index ["link_id", "event_name", "external_id"], name: "index_conversions_on_link_event_external_id", unique: true, where: "(external_id IS NOT NULL)"
    t.index ["link_id"], name: "index_conversions_on_link_id"
  end

  create_table "copilot_runs", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "link_campaign_id"
    t.string "kind", null: false
    t.string "model"
    t.integer "input_tokens", default: 0, null: false
    t.integer "output_tokens", default: 0, null: false
    t.datetime "created_at", null: false
    t.index ["link_campaign_id"], name: "index_copilot_runs_on_link_campaign_id"
    t.index ["user_id", "created_at"], name: "index_copilot_runs_on_user_id_and_created_at"
    t.index ["user_id"], name: "index_copilot_runs_on_user_id"
  end

  create_table "creator_accounts", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "stripe_account_id", null: false
    t.boolean "charges_enabled", default: false, null: false
    t.boolean "payouts_enabled", default: false, null: false
    t.boolean "details_submitted", default: false, null: false
    t.string "country"
    t.string "default_currency"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "stripe_portal_configuration_id"
    t.index ["stripe_account_id"], name: "index_creator_accounts_on_stripe_account_id", unique: true
    t.index ["user_id"], name: "index_creator_accounts_on_user_id", unique: true
  end

  create_table "credit_wallets", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "product", default: "levelcode", null: false
    t.string "plan_key", null: false
    t.bigint "input_cap", null: false
    t.bigint "output_cap", null: false
    t.bigint "input_used", default: 0, null: false
    t.bigint "output_used", default: 0, null: false
    t.datetime "period_start"
    t.datetime "period_end"
    t.string "overage_policy", default: "throttle", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "budget_micros", default: 0, null: false
    t.bigint "spent_micros", default: 0, null: false
    t.index ["user_id", "product"], name: "index_credit_wallets_on_user_id_and_product", unique: true
    t.index ["user_id"], name: "index_credit_wallets_on_user_id"
  end

  create_table "custom_domains", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "hostname", null: false
    t.string "token", null: false
    t.string "status", default: "pending", null: false
    t.datetime "owned_at"
    t.datetime "pointed_at"
    t.datetime "secured_at"
    t.datetime "live_since"
    t.datetime "last_checked_at"
    t.datetime "next_check_at"
    t.integer "check_failures", default: 0, null: false
    t.jsonb "last_check", default: {}, null: false
    t.boolean "default", default: false, null: false
    t.string "root_url"
    t.string "not_found_url"
    t.datetime "live_notified_at"
    t.datetime "broken_notified_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "edge_id"
    t.datetime "edge_requested_at"
    t.integer "edge_requests", default: 0, null: false
    t.index ["edge_id"], name: "index_custom_domains_on_edge_id", unique: true, where: "(edge_id IS NOT NULL)"
    t.index ["hostname"], name: "index_custom_domains_on_proven_hostname", unique: true, where: "(owned_at IS NOT NULL)"
    t.index ["next_check_at"], name: "index_custom_domains_on_next_check_at"
    t.index ["token"], name: "index_custom_domains_on_token", unique: true
    t.index ["user_id", "hostname"], name: "index_custom_domains_on_user_id_and_hostname", unique: true
    t.index ["user_id"], name: "index_custom_domains_on_user_id"
    t.index ["user_id"], name: "index_custom_domains_one_default_per_user", unique: true, where: "\"default\""
  end

  create_table "follows", force: :cascade do |t|
    t.bigint "follower_id", null: false
    t.bigint "profile_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["follower_id", "profile_id"], name: "index_follows_on_follower_id_and_profile_id", unique: true
    t.index ["profile_id", "created_at", "id"], name: "index_follows_newest_per_profile", order: { created_at: :desc, id: :desc }
  end

  create_table "idempotency_keys", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "scope", null: false
    t.string "key", null: false
    t.string "fingerprint", null: false
    t.integer "response_status"
    t.text "response_body"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "created_at"], name: "index_idempotency_keys_on_user_id_and_created_at"
    t.index ["user_id", "scope", "key"], name: "index_idempotency_keys_on_user_id_and_scope_and_key", unique: true
  end

  create_table "link_campaigns", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "name", null: false
    t.string "state", default: "active", null: false
    t.text "description"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "accent_color", default: "#7c3aed", null: false
    t.boolean "default", default: false, null: false
    t.string "goal"
    t.bigint "budget_cents", default: 0, null: false
    t.string "currency", default: "USD", null: false
    t.date "starts_on"
    t.date "ends_on"
    t.string "destination_url"
    t.string "brand_name"
    t.text "offer"
    t.string "audience"
    t.text "audience_notes"
    t.jsonb "plan", default: {}, null: false
    t.integer "kpi_target"
    t.boolean "track_conversions", default: true, null: false
    t.datetime "launched_at"
    t.index ["accent_color"], name: "index_link_campaigns_on_accent_color"
    t.index ["user_id", "goal"], name: "index_link_campaigns_on_user_id_and_goal"
    t.index ["user_id"], name: "index_link_campaigns_on_user_id"
  end

  create_table "link_destination_histories", force: :cascade do |t|
    t.bigint "link_id", null: false
    t.string "destination_url", null: false
    t.datetime "active_from", null: false
    t.datetime "active_until"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["link_id", "active_from"], name: "index_link_destination_histories_on_link_id_and_active_from"
    t.index ["link_id"], name: "index_link_destination_histories_on_link_id"
  end

  create_table "link_governance_logs", force: :cascade do |t|
    t.bigint "link_id", null: false
    t.bigint "user_id"
    t.string "action", null: false
    t.jsonb "before_state", default: {}
    t.jsonb "after_state", default: {}
    t.string "reason"
    t.string "ip_address"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["link_id", "created_at"], name: "index_link_governance_logs_on_link_id_and_created_at"
    t.index ["link_id"], name: "index_link_governance_logs_on_link_id"
    t.index ["user_id"], name: "index_link_governance_logs_on_user_id"
  end

  create_table "link_routing_rules", force: :cascade do |t|
    t.bigint "link_id", null: false
    t.string "rule_type", null: false
    t.jsonb "conditions", default: {}
    t.string "destination_url", null: false
    t.integer "weight"
    t.integer "priority", default: 0, null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["link_id", "priority"], name: "index_link_routing_rules_on_link_id_and_priority"
    t.index ["link_id"], name: "index_link_routing_rules_on_link_id"
  end

  create_table "links", force: :cascade do |t|
    t.string "lookup_code"
    t.string "original_url"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.string "title"
    t.text "description"
    t.boolean "is_safe"
    t.datetime "last_scanned_at"
    t.integer "scan_failures", default: 0
    t.integer "clicks_count", default: 0, null: false
    t.string "state", default: "active", null: false
    t.boolean "governance_enabled", default: false, null: false
    t.datetime "activates_at"
    t.datetime "expires_at"
    t.integer "click_cap"
    t.string "expired_redirect_url"
    t.string "paused_redirect_url"
    t.boolean "password_protected", default: false, null: false
    t.string "password_digest"
    t.bigint "link_campaign_id"
    t.bigint "campaign_channel_id"
    t.string "variant"
    t.bigint "custom_domain_id"
    t.bigint "shop_listing_id"
    t.string "shop_channel"
    t.index "shop_listing_id, lower((shop_channel)::text)", name: "unique_shop_channel", unique: true, where: "(shop_listing_id IS NOT NULL)"
    t.index ["activates_at"], name: "index_links_on_activates_at"
    t.index ["campaign_channel_id"], name: "index_links_on_campaign_channel_id"
    t.index ["custom_domain_id"], name: "index_links_on_custom_domain_id"
    t.index ["expires_at"], name: "index_links_on_expires_at"
    t.index ["is_safe", "last_scanned_at"], name: "index_links_on_is_safe_and_last_scanned_at"
    t.index ["is_safe"], name: "index_links_on_is_safe"
    t.index ["last_scanned_at"], name: "index_links_on_last_scanned_at"
    t.index ["link_campaign_id"], name: "index_links_on_link_campaign_id"
    t.index ["state"], name: "index_links_on_state"
    t.index ["user_id", "clicks_count"], name: "index_links_on_user_and_clicks_count"
    t.index ["user_id", "created_at"], name: "index_links_on_user_and_created"
    t.index ["user_id"], name: "index_links_on_user_id"
  end

  create_table "media_assets", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "kind", default: "image", null: false
    t.string "status", default: "uploading", null: false
    t.string "visibility", default: "public", null: false
    t.string "token", null: false
    t.string "content_type", null: false
    t.bigint "byte_size", null: false
    t.integer "width"
    t.integer "height"
    t.string "dominant_color"
    t.text "placeholder"
    t.jsonb "variants", default: {}, null: false
    t.jsonb "crop", default: {}, null: false
    t.string "error"
    t.datetime "uploaded_at"
    t.datetime "processed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "post_id"
    t.integer "position", default: 0, null: false
    t.text "alt_text"
    t.jsonb "moderation", default: {}, null: false
    t.index ["post_id", "position"], name: "index_media_assets_on_post_id_and_position"
    t.index ["status", "created_at"], name: "index_media_assets_on_status_and_created_at"
    t.index ["token"], name: "index_media_assets_on_token", unique: true
    t.index ["user_id", "created_at"], name: "index_media_assets_on_user_id_and_created_at"
  end

  create_table "media_file_cleanups", force: :cascade do |t|
    t.bigint "media_asset_id", null: false
    t.string "upload_key", null: false
    t.string "variant_keys", default: [], null: false, array: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["media_asset_id"], name: "index_media_file_cleanups_on_media_asset_id", unique: true
  end

  create_table "media_safety_cases", force: :cascade do |t|
    t.bigint "media_asset_id", null: false
    t.bigint "user_id", null: false
    t.string "upload_key", null: false
    t.string "signal", null: false
    t.string "provider_reference", null: false
    t.datetime "uploaded_at"
    t.datetime "preserved_at"
    t.datetime "alerted_at"
    t.datetime "source_removed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["media_asset_id"], name: "index_media_safety_cases_on_media_asset_id", unique: true
  end

  create_table "membership_payments", force: :cascade do |t|
    t.bigint "membership_id"
    t.string "stripe_invoice_id", null: false
    t.string "stripe_payment_intent_id"
    t.integer "amount_cents", default: 0, null: false
    t.integer "fee_cents", default: 0, null: false
    t.integer "refunded_cents", default: 0, null: false
    t.string "currency"
    t.datetime "paid_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["membership_id"], name: "index_membership_payments_on_membership_id"
    t.index ["stripe_invoice_id"], name: "index_membership_payments_on_stripe_invoice_id", unique: true
    t.index ["stripe_payment_intent_id"], name: "index_membership_payments_on_stripe_payment_intent_id"
  end

  create_table "membership_tiers", force: :cascade do |t|
    t.bigint "profile_id", null: false
    t.string "name", null: false
    t.integer "price_cents", null: false
    t.string "currency", default: "USD", null: false
    t.string "interval", default: "month", null: false
    t.jsonb "benefits", default: [], null: false
    t.text "welcome_note"
    t.integer "position", default: 0, null: false
    t.boolean "active", default: true, null: false
    t.string "stripe_product_id"
    t.string "stripe_price_id"
    t.string "stripe_price_key"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["profile_id", "position"], name: "index_membership_tiers_on_profile_id_and_position"
  end

  create_table "memberships", force: :cascade do |t|
    t.bigint "profile_id", null: false
    t.bigint "member_user_id", null: false
    t.bigint "tier_id"
    t.string "kind", default: "tier", null: false
    t.string "status", default: "incomplete", null: false
    t.integer "amount_cents", null: false
    t.string "currency", null: false
    t.string "interval", null: false
    t.integer "platform_fee_bps", default: 0, null: false
    t.string "stripe_checkout_session_id"
    t.string "stripe_subscription_id"
    t.string "stripe_customer_id"
    t.datetime "current_period_end"
    t.boolean "cancel_at_period_end", default: false, null: false
    t.datetime "started_at"
    t.datetime "ended_at"
    t.integer "total_paid_cents", default: 0, null: false
    t.boolean "notify_posts", default: true, null: false
    t.datetime "creator_notified_at"
    t.bigint "click_id"
    t.bigint "link_id"
    t.bigint "link_campaign_id"
    t.bigint "campaign_channel_id"
    t.bigint "post_id"
    t.jsonb "utm", default: {}, null: false
    t.string "referrer"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["member_user_id", "status"], name: "index_memberships_on_member_user_id_and_status"
    t.index ["post_id"], name: "index_memberships_on_post_id"
    t.index ["profile_id", "status"], name: "index_memberships_on_profile_id_and_status"
    t.index ["profile_id"], name: "index_memberships_on_profile_id"
    t.index ["stripe_checkout_session_id"], name: "index_memberships_on_stripe_checkout_session_id", unique: true, where: "(stripe_checkout_session_id IS NOT NULL)"
    t.index ["stripe_subscription_id"], name: "index_memberships_on_stripe_subscription_id", unique: true, where: "(stripe_subscription_id IS NOT NULL)"
    t.index ["tier_id"], name: "index_memberships_on_tier_id"
  end

  create_table "notifications", force: :cascade do |t|
    t.bigint "recipient_id", null: false
    t.bigint "actor_id"
    t.string "kind", null: false
    t.string "subject_type"
    t.bigint "subject_id"
    t.jsonb "data", default: {}, null: false
    t.datetime "read_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "emailed_at"
    t.index ["actor_id"], name: "index_notifications_on_actor_id"
    t.index ["recipient_id", "created_at"], name: "index_notifications_on_recipient_id_and_created_at"
    t.index ["recipient_id", "kind", "subject_type", "subject_id"], name: "index_notifications_once_per_subject", unique: true
    t.index ["recipient_id", "read_at"], name: "index_notifications_on_recipient_id_and_read_at"
  end

  create_table "page_views", force: :cascade do |t|
    t.bigint "brand_page_id", null: false
    t.string "ip_address"
    t.text "user_agent"
    t.string "referrer"
    t.string "country"
    t.string "city"
    t.string "region"
    t.string "browser"
    t.string "browser_version"
    t.string "os"
    t.string "os_version"
    t.string "device_type"
    t.datetime "visited_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["brand_page_id", "visited_at"], name: "index_page_views_on_brand_page_id_and_visited_at"
    t.index ["brand_page_id"], name: "index_page_views_on_brand_page_id"
    t.index ["country"], name: "index_page_views_on_country"
    t.index ["device_type"], name: "index_page_views_on_device_type"
    t.index ["visited_at"], name: "index_page_views_on_visited_at"
  end

  create_table "pixel_attachments", force: :cascade do |t|
    t.bigint "tracking_pixel_id", null: false
    t.string "attachable_type", null: false
    t.bigint "attachable_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["attachable_type", "attachable_id"], name: "index_pixel_attachments_on_attachable"
    t.index ["tracking_pixel_id", "attachable_type", "attachable_id"], name: "index_pixel_attachments_uniqueness", unique: true
    t.index ["tracking_pixel_id"], name: "index_pixel_attachments_on_tracking_pixel_id"
  end

  create_table "plans", force: :cascade do |t|
    t.bigint "subscription_id", null: false
    t.integer "links"
    t.integer "qr_codes"
    t.integer "brand_pages"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "name", default: "Free", null: false
    t.integer "campaigns"
    t.index ["subscription_id"], name: "index_plans_on_subscription_id"
  end

  create_table "post_daily_stats", force: :cascade do |t|
    t.bigint "post_id", null: false
    t.date "date", null: false
    t.integer "views", default: 0, null: false
    t.integer "unique_viewers", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "video_plays", default: 0, null: false
    t.integer "video_completions", default: 0, null: false
    t.index ["post_id", "date"], name: "index_post_daily_stats_on_post_id_and_date", unique: true
  end

  create_table "post_likes", force: :cascade do |t|
    t.bigint "post_id", null: false
    t.bigint "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "reaction", default: "heart", null: false
    t.index ["post_id", "user_id"], name: "index_post_likes_on_post_id_and_user_id", unique: true
    t.index ["user_id"], name: "index_post_likes_on_user_id"
    t.check_constraint "reaction::text = ANY (ARRAY['heart'::character varying, 'thumbs_up'::character varying, 'smile'::character varying, 'laugh'::character varying, 'wow'::character varying, 'fire'::character varying]::text[])", name: "post_likes_valid_reaction"
  end

  create_table "post_saves", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "post_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["post_id"], name: "index_post_saves_on_post_id"
    t.index ["user_id", "created_at", "id"], name: "index_post_saves_newest_per_user", order: { created_at: :desc, id: :desc }
    t.index ["user_id", "post_id"], name: "index_post_saves_on_user_id_and_post_id", unique: true
  end

  create_table "post_tags", force: :cascade do |t|
    t.bigint "post_id", null: false
    t.bigint "tag_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["post_id", "tag_id"], name: "index_post_tags_on_post_id_and_tag_id", unique: true
    t.index ["tag_id"], name: "index_post_tags_on_tag_id"
  end

  create_table "posts", force: :cascade do |t|
    t.bigint "profile_id", null: false
    t.bigint "user_id", null: false
    t.bigint "link_id"
    t.string "code"
    t.text "caption"
    t.string "status", default: "draft", null: false
    t.string "audience", default: "public", null: false
    t.string "aspect", default: "4:5", null: false
    t.datetime "published_at"
    t.datetime "scheduled_at"
    t.datetime "pinned_at"
    t.boolean "ask_for_support", default: false, null: false
    t.boolean "show_support_count", default: false, null: false
    t.integer "photos_count", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "min_tier_id"
    t.datetime "members_notified_at"
    t.integer "likes_count", default: 0, null: false
    t.integer "comments_count", default: 0, null: false
    t.integer "saves_count", default: 0, null: false
    t.string "comments_mode", default: "everyone", null: false
    t.datetime "schedule_when_ready_at"
    t.bigint "members_notified_through"
    t.string "public_preview", limit: 160
    t.index ["code"], name: "index_posts_on_code", unique: true, where: "(code IS NOT NULL)"
    t.index ["link_id"], name: "index_posts_on_link_id", unique: true
    t.index ["min_tier_id"], name: "index_posts_on_min_tier_id"
    t.index ["profile_id", "published_at", "id"], name: "index_posts_published_grid", order: { published_at: :desc, id: :desc }, where: "((status)::text = 'published'::text)"
    t.index ["profile_id", "status", "updated_at"], name: "index_posts_on_profile_status_updated"
    t.index ["scheduled_at"], name: "index_posts_due", where: "((status)::text = 'scheduled'::text)"
    t.index ["user_id"], name: "index_posts_on_user_id"
  end

  create_table "processed_stripe_events", force: :cascade do |t|
    t.string "stripe_event_id", null: false
    t.string "event_type", null: false
    t.datetime "processed_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["event_type"], name: "index_processed_stripe_events_on_event_type"
    t.index ["processed_at"], name: "index_processed_stripe_events_on_processed_at"
    t.index ["stripe_event_id"], name: "index_processed_stripe_events_on_stripe_event_id", unique: true
  end

  create_table "profile_links", force: :cascade do |t|
    t.bigint "profile_id", null: false
    t.bigint "link_id", null: false
    t.integer "position", default: 0, null: false
    t.boolean "pinned", default: false, null: false
    t.boolean "visible", default: true, null: false
    t.string "title_override"
    t.string "tag"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["link_id"], name: "index_profile_links_on_link_id"
    t.index ["profile_id", "link_id"], name: "index_profile_links_on_profile_id_and_link_id", unique: true
    t.index ["profile_id", "position"], name: "index_profile_links_on_profile_id_and_position"
    t.index ["profile_id"], name: "index_profile_links_on_profile_id"
  end

  create_table "profile_photos", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "storage_key", null: false
    t.datetime "uploaded_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["storage_key"], name: "index_profile_photos_on_storage_key", unique: true
    t.index ["user_id", "id"], name: "index_profile_photos_on_user_id_and_id"
  end

  create_table "profiles", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "handle", null: false
    t.string "display_name"
    t.text "bio"
    t.string "location"
    t.string "website"
    t.string "accent", default: "violet", null: false
    t.boolean "verified", default: false, null: false
    t.jsonb "socials", default: {}, null: false
    t.jsonb "privacy", default: {"is_public" => true, "allow_follow" => true, "allow_messages" => false, "show_followers" => true}, null: false
    t.integer "followers_count", default: 0, null: false
    t.integer "following_count", default: 0, null: false
    t.datetime "published_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "social_order", default: [], null: false
    t.jsonb "features", default: [], null: false
    t.bigint "cover_media_asset_id"
    t.jsonb "hidden_words", default: [], null: false
    t.boolean "hide_offensive_comments", default: true, null: false
    t.index "lower((COALESCE(display_name, ''::character varying))::text) gin_trgm_ops", name: "index_profiles_on_display_name_trgm", using: :gin
    t.index "lower((handle)::text) gin_trgm_ops", name: "index_profiles_on_handle_trgm", using: :gin
    t.index "lower((handle)::text)", name: "index_profiles_on_lower_handle", unique: true
    t.index ["cover_media_asset_id"], name: "index_profiles_on_cover_media_asset_id"
    t.index ["user_id"], name: "index_profiles_on_user_id", unique: true
  end

  create_table "qr_codes", force: :cascade do |t|
    t.bigint "link_id", null: false
    t.bigint "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "image"
    t.integer "scans_count", default: 0, null: false
    t.index ["link_id"], name: "index_qr_codes_on_link_id"
    t.index ["user_id"], name: "index_qr_codes_on_user_id"
  end

  create_table "rekognition_usages", primary_key: "month", id: :date, force: :cascade do |t|
    t.bigint "attempts", null: false
    t.check_constraint "attempts >= 0", name: "rekognition_attempts_nonnegative"
  end

  create_table "reports", force: :cascade do |t|
    t.bigint "reporter_id"
    t.string "subject_type", null: false
    t.bigint "subject_id", null: false
    t.string "reason", null: false
    t.text "details"
    t.string "status", default: "open", null: false
    t.bigint "resolved_by_id"
    t.datetime "resolved_at"
    t.text "resolution_note"
    t.string "reporter_fingerprint"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "subject_user_id"
    t.index ["reporter_id"], name: "index_reports_on_reporter_id"
    t.index ["resolved_by_id"], name: "index_reports_on_resolved_by_id"
    t.index ["status", "created_at"], name: "index_reports_on_status_and_created_at"
    t.index ["subject_type", "subject_id"], name: "index_reports_on_subject"
  end

  create_table "resources", force: :cascade do |t|
    t.bigint "page_id", null: false
    t.string "linkable_type", null: false
    t.bigint "linkable_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "sort_order", default: 0, null: false
    t.string "color"
    t.index ["linkable_type", "linkable_id"], name: "index_resources_on_linkable"
    t.index ["page_id", "linkable_type", "linkable_id"], name: "index_resources_on_page_and_linkable"
    t.index ["page_id", "sort_order"], name: "index_resources_on_page_id_and_sort_order"
    t.index ["page_id"], name: "index_resources_on_page_id"
  end

  create_table "shop_listings", force: :cascade do |t|
    t.bigint "profile_id", null: false
    t.string "kind", null: false
    t.string "title", null: false
    t.text "description", null: false
    t.string "cover_key"
    t.integer "amount_cents", null: false
    t.string "currency", null: false
    t.integer "delivery_days"
    t.string "file_key"
    t.string "filename"
    t.boolean "published", default: false, null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["profile_id"], name: "index_shop_listings_on_profile_id"
  end

  create_table "shop_orders", force: :cascade do |t|
    t.bigint "shop_listing_id", null: false
    t.bigint "buyer_id"
    t.string "kind", null: false
    t.string "title", null: false
    t.text "description", null: false
    t.integer "amount_cents", null: false
    t.string "currency", null: false
    t.integer "platform_fee_cents", null: false
    t.integer "refunded_cents", default: 0, null: false
    t.integer "delivery_days"
    t.string "file_key"
    t.string "filename"
    t.text "brief"
    t.string "status", default: "pending", null: false
    t.datetime "paid_at"
    t.datetime "delivered_at"
    t.string "stripe_account_id", null: false
    t.string "stripe_checkout_session_id"
    t.string "stripe_payment_intent_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "click_id"
    t.string "click_uid"
    t.bigint "source_link_id"
    t.string "source_label"
    t.boolean "source_qr", default: false, null: false
    t.uuid "guest_key"
    t.string "guest_email"
    t.index ["buyer_id", "shop_listing_id"], name: "one_active_download_per_buyer", unique: true, where: "(((kind)::text = 'download'::text) AND ((status)::text = ANY ((ARRAY['pending'::character varying, 'delivered'::character varying])::text[])))"
    t.index ["buyer_id"], name: "index_shop_orders_on_buyer_id"
    t.index ["file_key"], name: "index_shop_orders_on_file_key", where: "(file_key IS NOT NULL)"
    t.index ["shop_listing_id", "guest_key"], name: "one_active_guest_checkout", unique: true, where: "((guest_key IS NOT NULL) AND ((status)::text = ANY ((ARRAY['pending'::character varying, 'delivered'::character varying])::text[])))"
    t.index ["shop_listing_id"], name: "index_shop_orders_on_shop_listing_id"
    t.index ["stripe_checkout_session_id"], name: "index_shop_orders_on_stripe_checkout_session_id", unique: true
    t.index ["stripe_payment_intent_id"], name: "index_shop_orders_on_stripe_payment_intent_id", unique: true
    t.check_constraint "guest_key IS NULL AND guest_email IS NULL OR guest_key IS NOT NULL AND buyer_id IS NULL AND kind::text = 'download'::text", name: "guest_downloads_only"
  end

  create_table "sign_in_links", force: :cascade do |t|
    t.string "email", null: false
    t.bigint "user_id"
    t.string "token_digest", null: false
    t.string "code_digest", null: false
    t.integer "attempts", default: 0, null: false
    t.datetime "expires_at", null: false
    t.datetime "used_at"
    t.string "name"
    t.string "return_to"
    t.jsonb "attribution"
    t.boolean "terms_accepted", default: false, null: false
    t.string "requested_ip"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["email", "created_at"], name: "index_sign_in_links_on_email_and_created_at"
    t.index ["token_digest"], name: "index_sign_in_links_on_token_digest", unique: true
    t.index ["user_id"], name: "index_sign_in_links_on_user_id"
  end

  create_table "subscriptions", force: :cascade do |t|
    t.string "customer_id"
    t.bigint "user_id", null: false
    t.string "status"
    t.datetime "current_period_end"
    t.datetime "current_period_start"
    t.string "interval"
    t.string "subscription_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "cancel_at_period_end", default: false, null: false
    t.string "stripe_price_id"
    t.string "product", default: "linkly", null: false
    t.integer "mrr_cents", default: 0, null: false
    t.datetime "paying_since"
    t.datetime "canceled_at"
    t.datetime "past_due_since"
    t.jsonb "dunning", default: {}, null: false
    t.datetime "paused_until"
    t.index ["past_due_since"], name: "index_subscriptions_on_past_due_since"
    t.index ["product", "status"], name: "index_subscriptions_on_product_and_status"
    t.index ["user_id", "product"], name: "index_subscriptions_on_user_id_and_product"
    t.index ["user_id"], name: "index_subscriptions_on_user_id"
  end

  create_table "support_pages", force: :cascade do |t|
    t.bigint "profile_id", null: false
    t.boolean "enabled", default: false, null: false
    t.string "unit_name", default: "coffee", null: false
    t.string "unit_emoji", default: "☕", null: false
    t.integer "unit_price_cents", default: 500, null: false
    t.string "currency", default: "USD", null: false
    t.jsonb "suggested_quantities", default: [1, 3, 5], null: false
    t.boolean "allow_custom_amount", default: true, null: false
    t.string "headline"
    t.text "thank_you_message"
    t.string "goal_title"
    t.bigint "goal_amount_cents"
    t.datetime "goal_started_at"
    t.boolean "show_supporters", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "stripe_monthly_product_id"
    t.text "support_message"
    t.index ["profile_id"], name: "index_support_pages_on_profile_id", unique: true
  end

  create_table "supports", force: :cascade do |t|
    t.bigint "support_page_id", null: false
    t.bigint "profile_id", null: false
    t.bigint "user_id", null: false
    t.bigint "amount_cents", null: false
    t.string "currency", default: "USD", null: false
    t.integer "quantity", default: 1, null: false
    t.bigint "platform_fee_cents", default: 0, null: false
    t.string "supporter_name"
    t.string "supporter_email"
    t.text "message"
    t.boolean "is_private", default: false, null: false
    t.string "status", default: "pending", null: false
    t.string "stripe_checkout_session_id"
    t.string "stripe_payment_intent_id"
    t.bigint "click_id"
    t.bigint "link_id"
    t.bigint "link_campaign_id"
    t.bigint "campaign_channel_id"
    t.jsonb "utm", default: {}, null: false
    t.string "referrer"
    t.text "reply"
    t.datetime "replied_at"
    t.boolean "hidden", default: false, null: false
    t.datetime "paid_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "supporter_user_id"
    t.datetime "creator_notified_at"
    t.bigint "post_id"
    t.index "lower((supporter_email)::text)", name: "index_supports_on_lower_supporter_email"
    t.index ["campaign_channel_id"], name: "index_supports_on_campaign_channel_id"
    t.index ["click_id"], name: "index_supports_on_click_id"
    t.index ["link_campaign_id"], name: "index_supports_on_link_campaign_id"
    t.index ["link_id"], name: "index_supports_on_link_id"
    t.index ["post_id"], name: "index_supports_on_post_id"
    t.index ["profile_id"], name: "index_supports_on_profile_id"
    t.index ["stripe_checkout_session_id"], name: "index_supports_on_stripe_checkout_session_id", unique: true, where: "(stripe_checkout_session_id IS NOT NULL)"
    t.index ["stripe_payment_intent_id"], name: "index_supports_on_stripe_payment_intent_id"
    t.index ["support_page_id"], name: "index_supports_on_support_page_id"
    t.index ["supporter_user_id"], name: "index_supports_on_supporter_user_id"
    t.index ["user_id", "status", "paid_at"], name: "index_supports_on_user_id_and_status_and_paid_at"
  end

  create_table "tags", force: :cascade do |t|
    t.string "name", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["name"], name: "index_tags_on_name", unique: true
    t.index ["name"], name: "index_tags_on_name_trgm", opclass: :gin_trgm_ops, using: :gin
  end

  create_table "threat_detections", force: :cascade do |t|
    t.string "detectable_type", null: false
    t.bigint "detectable_id", null: false
    t.string "url", null: false
    t.json "threat_types", default: []
    t.json "platform_types", default: []
    t.string "severity"
    t.string "status", default: "active"
    t.text "notes"
    t.datetime "resolved_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_at"], name: "index_threat_detections_on_created_at"
    t.index ["detectable_type", "detectable_id", "status"], name: "idx_on_detectable_type_detectable_id_status_ac4e47f857"
    t.index ["detectable_type", "detectable_id"], name: "index_threat_detections_on_detectable"
    t.index ["status"], name: "index_threat_detections_on_status"
  end

  create_table "tracking_pixels", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "provider", null: false
    t.string "pixel_id", null: false
    t.string "name"
    t.boolean "active", default: true, null: false
    t.string "consent_mode", default: "skip_regulated", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "provider", "pixel_id"], name: "index_tracking_pixels_on_user_id_and_provider_and_pixel_id", unique: true
    t.index ["user_id"], name: "index_tracking_pixels_on_user_id"
  end

  create_table "usage_events", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "request_id"
    t.string "model"
    t.string "provider"
    t.bigint "input_tokens", default: 0, null: false
    t.bigint "output_tokens", default: 0, null: false
    t.bigint "cached_input_tokens", default: 0, null: false
    t.bigint "cost_micros", default: 0, null: false
    t.datetime "created_at", null: false
    t.index ["request_id"], name: "index_usage_events_on_request_id_unique", unique: true, where: "(request_id IS NOT NULL)"
    t.index ["user_id", "created_at"], name: "index_usage_events_on_user_id_and_created_at"
    t.index ["user_id"], name: "index_usage_events_on_user_id"
  end

  create_table "usage_feedbacks", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "model"
    t.string "rating", null: false
    t.string "request_id"
    t.datetime "created_at", null: false
    t.index ["user_id", "created_at"], name: "index_usage_feedbacks_on_user_id_and_created_at"
    t.index ["user_id"], name: "index_usage_feedbacks_on_user_id"
  end

  create_table "users", force: :cascade do |t|
    t.string "email", default: "", null: false
    t.string "encrypted_password", default: "", null: false
    t.string "reset_password_token"
    t.datetime "reset_password_sent_at"
    t.datetime "remember_created_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "jti", null: false
    t.string "stripe_id"
    t.boolean "terms_accepted", default: false, null: false
    t.string "avatar"
    t.string "provider"
    t.string "uid"
    t.datetime "terms_accepted_at"
    t.string "terms_accepted_version"
    t.string "role", default: "member", null: false
    t.string "last_country"
    t.datetime "last_seen_at"
    t.jsonb "signup_attribution"
    t.jsonb "email_preferences", default: {}, null: false
    t.datetime "last_weekly_results_at"
    t.datetime "first_click_at"
    t.datetime "getting_started_hidden_at"
    t.string "onboarding", default: "creator", null: false
    t.datetime "activity_email_due_at"
    t.datetime "activity_emailed_at"
    t.datetime "avatar_uploaded_at"
    t.string "levelcode_stripe_id"
    t.string "signup_product", default: "thinly", null: false
    t.datetime "email_verified_at"
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["jti"], name: "index_users_on_jti", unique: true
    t.index ["last_seen_at"], name: "index_users_on_last_seen_at"
    t.index ["levelcode_stripe_id"], name: "index_users_on_levelcode_stripe_id"
    t.index ["onboarding"], name: "index_users_on_onboarding"
    t.index ["provider", "uid"], name: "index_users_on_provider_and_uid", unique: true
    t.index ["reset_password_token"], name: "index_users_on_reset_password_token", unique: true
  end

  create_table "web_vital_buckets", force: :cascade do |t|
    t.date "date", null: false
    t.string "metric", null: false
    t.string "page", null: false
    t.string "device", null: false
    t.integer "bucket", null: false
    t.integer "count", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["date", "metric", "page", "device", "bucket"], name: "index_web_vital_buckets_once", unique: true
  end

  add_foreign_key "account_events", "users", on_delete: :nullify
  add_foreign_key "api_keys", "users"
  add_foreign_key "api_requests", "plans"
  add_foreign_key "auth_events", "users"
  add_foreign_key "blocks", "users", column: "blocked_id", on_delete: :cascade
  add_foreign_key "blocks", "users", column: "blocker_id", on_delete: :cascade
  add_foreign_key "brand_claim_events", "brand_claims", on_delete: :cascade
  add_foreign_key "brand_claim_events", "users", column: "actor_id", on_delete: :nullify
  add_foreign_key "brand_claims", "brand_claims", column: "renewal_of_id", on_delete: :nullify
  add_foreign_key "brand_claims", "profiles", on_delete: :cascade
  add_foreign_key "brand_pages", "brand_pages", column: "published_version_id"
  add_foreign_key "brand_pages", "users"
  add_foreign_key "campaign_channels", "link_campaigns", on_delete: :cascade
  add_foreign_key "campaign_spends", "campaign_channels", on_delete: :cascade
  add_foreign_key "campaign_spends", "link_campaigns", on_delete: :cascade
  add_foreign_key "clicks", "links"
  add_foreign_key "collection_posts", "collections", on_delete: :cascade
  add_foreign_key "collection_posts", "posts", on_delete: :cascade
  add_foreign_key "collections", "media_assets", column: "cover_media_asset_id", on_delete: :nullify
  add_foreign_key "collections", "profiles", on_delete: :cascade
  add_foreign_key "comments", "comments", column: "parent_id", on_delete: :cascade
  add_foreign_key "comments", "posts", on_delete: :cascade
  add_foreign_key "comments", "users", column: "removed_by_id", on_delete: :nullify
  add_foreign_key "comments", "users", on_delete: :cascade
  add_foreign_key "conversions", "campaign_channels", on_delete: :nullify
  add_foreign_key "conversions", "clicks", on_delete: :nullify
  add_foreign_key "conversions", "link_campaigns", on_delete: :nullify
  add_foreign_key "conversions", "links", on_delete: :cascade
  add_foreign_key "copilot_runs", "link_campaigns", on_delete: :nullify
  add_foreign_key "copilot_runs", "users"
  add_foreign_key "creator_accounts", "users"
  add_foreign_key "credit_wallets", "users"
  add_foreign_key "custom_domains", "users"
  add_foreign_key "follows", "profiles", on_delete: :cascade
  add_foreign_key "follows", "users", column: "follower_id", on_delete: :cascade
  add_foreign_key "idempotency_keys", "users", on_delete: :cascade
  add_foreign_key "link_campaigns", "users"
  add_foreign_key "link_destination_histories", "links"
  add_foreign_key "link_governance_logs", "links"
  add_foreign_key "link_governance_logs", "users"
  add_foreign_key "link_routing_rules", "links"
  add_foreign_key "links", "campaign_channels", on_delete: :nullify
  add_foreign_key "links", "custom_domains", on_delete: :nullify
  add_foreign_key "links", "link_campaigns"
  add_foreign_key "links", "shop_listings"
  add_foreign_key "links", "users"
  add_foreign_key "media_assets", "posts", on_delete: :nullify
  add_foreign_key "media_assets", "users", on_delete: :cascade
  add_foreign_key "membership_payments", "memberships", on_delete: :cascade
  add_foreign_key "membership_tiers", "profiles", on_delete: :cascade
  add_foreign_key "memberships", "membership_tiers", column: "tier_id", on_delete: :nullify
  add_foreign_key "memberships", "posts", on_delete: :nullify
  add_foreign_key "memberships", "profiles", on_delete: :cascade
  add_foreign_key "memberships", "users", column: "member_user_id", on_delete: :cascade
  add_foreign_key "notifications", "users", column: "actor_id", on_delete: :nullify
  add_foreign_key "notifications", "users", column: "recipient_id", on_delete: :cascade
  add_foreign_key "page_views", "brand_pages"
  add_foreign_key "pixel_attachments", "tracking_pixels", on_delete: :cascade
  add_foreign_key "plans", "subscriptions"
  add_foreign_key "post_daily_stats", "posts", on_delete: :cascade
  add_foreign_key "post_likes", "posts", on_delete: :cascade
  add_foreign_key "post_likes", "users", on_delete: :cascade
  add_foreign_key "post_saves", "posts", on_delete: :cascade
  add_foreign_key "post_saves", "users", on_delete: :cascade
  add_foreign_key "post_tags", "posts", on_delete: :cascade
  add_foreign_key "post_tags", "tags", on_delete: :cascade
  add_foreign_key "posts", "links", on_delete: :nullify
  add_foreign_key "posts", "membership_tiers", column: "min_tier_id", on_delete: :nullify
  add_foreign_key "posts", "profiles", on_delete: :cascade
  add_foreign_key "posts", "users", on_delete: :cascade
  add_foreign_key "profile_links", "links"
  add_foreign_key "profile_links", "profiles"
  add_foreign_key "profile_photos", "users"
  add_foreign_key "profiles", "media_assets", column: "cover_media_asset_id", on_delete: :nullify
  add_foreign_key "profiles", "users"
  add_foreign_key "qr_codes", "links"
  add_foreign_key "qr_codes", "users"
  add_foreign_key "reports", "users", column: "reporter_id", on_delete: :nullify
  add_foreign_key "reports", "users", column: "resolved_by_id", on_delete: :nullify
  add_foreign_key "resources", "brand_pages", column: "page_id"
  add_foreign_key "shop_listings", "profiles"
  add_foreign_key "shop_orders", "shop_listings"
  add_foreign_key "shop_orders", "users", column: "buyer_id", on_delete: :nullify
  add_foreign_key "sign_in_links", "users", on_delete: :cascade
  add_foreign_key "subscriptions", "users"
  add_foreign_key "support_pages", "profiles", on_delete: :cascade
  add_foreign_key "supports", "campaign_channels", on_delete: :nullify
  add_foreign_key "supports", "clicks", on_delete: :nullify
  add_foreign_key "supports", "link_campaigns", on_delete: :nullify
  add_foreign_key "supports", "links", on_delete: :nullify
  add_foreign_key "supports", "posts", on_delete: :nullify
  add_foreign_key "supports", "profiles", on_delete: :cascade
  add_foreign_key "supports", "support_pages", on_delete: :cascade
  add_foreign_key "supports", "users"
  add_foreign_key "supports", "users", column: "supporter_user_id", on_delete: :nullify
  add_foreign_key "tracking_pixels", "users"
  add_foreign_key "usage_events", "users"
  add_foreign_key "usage_feedbacks", "users"
end
