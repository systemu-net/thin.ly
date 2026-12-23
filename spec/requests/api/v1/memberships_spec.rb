require "rails_helper"

# Memberships (CREATOR_PAGES.md §2–3 and §10, phase 3), from both sides.
RSpec.describe "Memberships", type: :request do
  include AuthHelpers

  let!(:profile) { make_members_creator }
  let(:creator) { profile.user }
  let(:fan) { create(:user, onboarding: "fan") }

  describe "joining" do
    before { stub_membership_stripe }

    def join(params = {}, as: fan, **more)
      post "/api/v1/profiles/maria/memberships", params: params.merge(more), headers: as ? auth_headers(as) : {}, as: :json
      response.parsed_body
    end

    it "returns to the requested exclusive after payment or cancellation, without granting early access" do
      tier = create_tier(profile, price_cents: 6_000, interval: "year")
      record = publish_post(profile, photos: 0, audience: "members", min_tier: tier)
      join(tier_id: tier.id, post_code: record.code, unlock_post: true)
      expect(response).to have_http_status(:created)
      expect(Membership.last.post).to eq(record)
      expect(Membership.last.unlocks?(record)).to be(false)
      base = "#{SupportPayments.app_host}#{record.page_path}"
      expect(stripe_calls[:checkout].sole[:params]).to include(
        success_url: "#{base}?unlock=success&session_id={CHECKOUT_SESSION_ID}", cancel_url: "#{base}?unlock=cancelled"
      )
    end

    it "checks eligibility and returns to the post for a form-encoded unlock" do
      record = publish_post(profile, photos: 0, audience: "members", min_tier: create_tier(profile))
      path = "/api/v1/profiles/maria/memberships"
      params = { post_code: record.code, unlock_post: "true" }
      post path, params: params.merge(monthly_amount_cents: 300), headers: auth_headers(fan)
      expect(response).to have_http_status(:unprocessable_content)
      expect(stripe_calls[:checkout]).to be_empty

      post path, params: params.merge(tier_id: record.min_tier_id), headers: auth_headers(fan)
      expect(response).to have_http_status(:created)
      expect(stripe_calls[:checkout].sole[:params][:cancel_url]).to end_with("#{record.page_path}?unlock=cancelled")
    end

    it "does not start checkout for a missing, public, or no longer qualifying post" do
      record = publish_post(profile, photos: 0, audience: "members", min_tier: create_tier(profile))
      [ "missing", publish_post(profile, photos: 0).code, record.code ].each do |code|
        join(monthly_amount_cents: 300, post_code: code, unlock_post: true)
        expect(response).to have_http_status(:unprocessable_content)
      end
      expect(stripe_calls[:checkout]).to be_empty
      expect(profile.memberships).to be_empty
    end

    it "opens a subscription checkout on the creator's account, with thin.ly's fee from the plan" do
      tier = create_tier(profile, name: "Inner circle", price_cents: 500)

      body = join(tier_id: tier.id)

      expect(response).to have_http_status(:created)
      expect(body["url"]).to start_with("https://checkout.stripe.com/")
      call = stripe_calls[:checkout].sole
      expect(call[:options]).to include(stripe_account: account_of(profile), idempotency_key: "thinly-membership-#{Membership.last.id}")
      expect(call[:params]).to include(mode: "subscription", customer_email: fan.email, line_items: [ { price: "price_1", quantity: 1 } ])
      expect(call[:params][:subscription_data]).to include(application_fee_percent: 5.0, metadata: hash_including(kind: "membership"))
      expect(stripe_calls[:product].sole[:options][:stripe_account]).to eq(account_of(profile))
      expect(Membership.last).to have_attributes(status: "incomplete", tier: tier, member: fan, amount_cents: 500, platform_fee_bps: 500,
                                                 stripe_checkout_session_id: "cs_test_1")
    end

    it "makes Stripe objects once, and a new price only when the tier's price changes" do
      tier = create_tier(profile)
      join(tier_id: tier.id)
      Membership.last.update!(status: "canceled")
      join(tier_id: tier.id, as: create(:user, onboarding: "fan"))
      expect([ stripe_calls[:product].size, stripe_calls[:price].size ]).to eq([ 1, 1 ])

      tier.update!(price_cents: 800)
      join(tier_id: tier.id, as: create(:user, onboarding: "fan"))

      expect(stripe_calls[:price].size).to eq(2)
      expect(stripe_calls[:price].last[:params]).to include(unit_amount: 800)
      expect(stripe_calls[:price_update].sole).to include(id: "price_1", params: { active: false })
    end

    it "turns support into a monthly membership at the supporter's amount" do
      join(monthly_amount_cents: 700)

      params = stripe_calls[:checkout].sole[:params]
      expect(params[:cancel_url]).to end_with("/@maria?membership=cancelled")
      expect(params[:line_items].sole[:price_data]).to include(unit_amount: 700, recurring: { interval: "month" }, product: "prod_1")
      expect(Membership.last).to have_attributes(kind: "monthly", tier: nil, amount_cents: 700, interval: "month")
      expect(profile.support_page.reload.stripe_monthly_product_id).to eq("prod_1")
    end

    it "asks for an account, and refuses the creator, members, blocked people and retired tiers" do
      tier = create_tier(profile)

      join({ tier_id: tier.id }, as: nil)
      expect(response).to have_http_status(:unauthorized)

      join({ tier_id: tier.id }, as: creator)
      expect(response.parsed_body["error"]).to include("your own page")

      create_membership(profile, member: fan, tier: tier)
      join(tier_id: tier.id)
      expect(response.parsed_body["error"]).to include("already a member")

      blocked = create(:user, onboarding: "fan")
      Block.create!(blocker: creator, blocked: blocked)
      join({ tier_id: tier.id }, as: blocked)
      expect(response.parsed_body["error"]).to include("can't join")

      tier.update!(active: false)
      join({ tier_id: tier.id }, as: create(:user, onboarding: "fan"))
      expect(response.parsed_body["error"]).to include("isn't available")
      expect(stripe_calls[:checkout]).to be_empty
    end

    it "isn't open while memberships are off or the creator's Stripe can't take payments" do
      tier = create_tier(profile)
      profile.disable_feature!(:members)
      join(tier_id: tier.id)
      expect(response).to have_http_status(:service_unavailable)

      profile.enable_feature!(:members)
      creator.creator_account.update!(charges_enabled: false)
      join(tier_id: tier.id)
      expect(response).to have_http_status(:service_unavailable)
    end

    it "confirms on the way back from Stripe, asking Stripe on the creator's account" do
      tier = create_tier(profile)
      join(tier_id: tier.id)
      allow(Stripe::Checkout::Session).to receive(:retrieve).with("cs_test_1", { stripe_account: account_of(profile) })
        .and_return(Stripe::Checkout::Session.construct_from(id: "cs_test_1", status: "complete", payment_status: "paid",
                                                              subscription: "sub_9", customer: "cus_9"))

      get "/api/v1/profiles/maria/memberships/confirm", params: { session_id: "cs_test_1" }, headers: auth_headers(fan)

      expect(response.parsed_body).to include("status" => "active", "label" => "Inner circle")
      expect(Membership.last).to have_attributes(status: "active", stripe_subscription_id: "sub_9")
    end
  end

  describe "tiers (the creator's side)" do
    it "needs memberships switched on, and isn't for fans" do
      get "/api/v1/membership_tiers"
      expect(response).to have_http_status(:unauthorized)

      get "/api/v1/membership_tiers", headers: auth_headers(make_poster(create(:user), handle: "lena").user)
      expect(response).to have_http_status(:forbidden)

      get "/api/v1/membership_tiers", headers: auth_headers(fan)
      expect(response).to have_http_status(:forbidden)
    end

    it "makes, edits and orders tiers without touching Stripe" do
      expect(Stripe::Product).not_to receive(:create)
      post "/api/v1/membership_tiers", params: { name: "Studio", price_cents: 900, interval: "month", benefits: [ "Early posts", " ", "A thank-you" ] },
                                       headers: auth_headers(creator), as: :json
      expect(response).to have_http_status(:created)
      expect(response.parsed_body["tier"]).to include("name" => "Studio", "benefits" => [ "Early posts", "A thank-you" ], "monthly_cents" => 900)
      expect(response.parsed_body).to include("limit" => 1, "plan" => "free", "live" => true)

      tier = MembershipTier.last
      patch "/api/v1/membership_tiers/#{tier.id}", params: { price_cents: 12_000, interval: "year" }, headers: auth_headers(creator), as: :json
      expect(response.parsed_body["tier"]).to include("price_cents" => 12_000, "interval" => "year", "monthly_cents" => 1_000)
    end

    it "keeps to the plan's number of tiers" do
      create_tier(profile)

      post "/api/v1/membership_tiers", params: { name: "Second", price_cents: 900, interval: "month" }, headers: auth_headers(creator), as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to include("Free plan includes 1 tier")
    end

    it "retires a tier with members instead of deleting it" do
      tier = create_tier(profile)
      create_membership(profile, tier: tier)

      delete "/api/v1/membership_tiers/#{tier.id}", headers: auth_headers(creator)

      expect(tier.reload.active).to be(false)
      empty = create_tier(profile, name: "Empty")
      delete "/api/v1/membership_tiers/#{empty.id}", headers: auth_headers(creator)
      expect(MembershipTier.exists?(empty.id)).to be(false)
    end

    it "never reaches another creator's tier" do
      theirs = create_tier(make_members_creator(create(:user), handle: "lena"))

      patch "/api/v1/membership_tiers/#{theirs.id}", params: { name: "Mine" }, headers: auth_headers(creator), as: :json

      expect(response).to have_http_status(:not_found)
      expect(theirs.reload.name).to eq("Inner circle")
    end
  end

  describe "the members list" do
    it "shows who, which tier, since when, and what they've paid, with totals" do
      tier = create_tier(profile, price_cents: 500)
      member = create_membership(profile, tier: tier, total_paid_cents: 1_500)
      create_membership(profile, tier: tier, status: "canceled", total_paid_cents: 500)

      get "/api/v1/members", headers: auth_headers(creator)

      body = response.parsed_body
      expect(body["members"].sole).to include("id" => member.id, "label" => "Inner circle", "total_paid_cents" => 1_500, "status" => "active")
      expect(body["totals"]).to include("members" => 1, "monthly_cents" => 500, "paid_cents" => 2_000)

      get "/api/v1/members", params: { status: "ended" }, headers: auth_headers(creator)
      expect(response.parsed_body["members"].size).to eq(1)
    end
  end

  describe "managing a membership (the member's side)" do
    let(:membership) { create_membership(profile, member: fan, tier: create_tier(profile)) }

    it "lists the memberships someone holds and lets them stop post emails" do
      membership

      get "/api/v1/my/memberships", headers: auth_headers(fan)
      expect(response.parsed_body["memberships"].sole).to include("label" => "Inner circle", "creator" => hash_including("handle" => "maria"))

      patch "/api/v1/my/memberships/#{membership.id}", params: { notify_posts: false }, headers: auth_headers(fan), as: :json
      expect(membership.reload.notify_posts).to be(false)

      patch "/api/v1/my/memberships/#{membership.id}", params: { notify_posts: false }, headers: auth_headers(create(:user)), as: :json
      expect(response).to have_http_status(:not_found)
    end

    it "opens Stripe's portal on the creator's account, setting it up once" do
      allow(Stripe::BillingPortal::Configuration).to receive(:create).once.and_return(Stripe::StripeObject.construct_from(id: "bpc_1"))
      allow(Stripe::BillingPortal::Session).to receive(:create)
        .with(hash_including(customer: membership.stripe_customer_id, configuration: "bpc_1"), { stripe_account: account_of(profile) })
        .and_return(Stripe::StripeObject.construct_from(url: "https://billing.stripe.com/p/session_1"))

      2.times { post "/api/v1/my/memberships/#{membership.id}/portal", headers: auth_headers(fan) }

      expect(response.parsed_body["url"]).to eq("https://billing.stripe.com/p/session_1")
      expect(creator.creator_account.reload.stripe_portal_configuration_id).to eq("bpc_1")
    end
  end

  describe "members-only posts" do
    let(:dir) { Pathname(Dir.mktmpdir("members-only-spec")) }
    let(:tier) { create_tier(profile, price_cents: 500) }

    before { MediaStorage.backend = MediaStorage::Local.new(dir) }

    after do
      MediaStorage.backend = nil
      FileUtils.rm_rf(dir)
    end

    def members_post(min_tier: nil)
      photo = ready_photo(creator)
      with_media_files(photo)
      post "/api/v1/posts", params: { caption: "Studio secrets", photo_ids: [ photo.id ], status: "published",
                                      audience: "members", min_tier_id: min_tier&.id }, headers: auth_headers(creator), as: :json
      expect(response).to have_http_status(:created)
      Post.find(response.parsed_body.dig("post", "id"))
    end

    it "only previews what the creator explicitly publishes, and clears it on switching to public" do
      preview = "A look behind the scenes"
      post "/api/v1/posts", params: { caption: "Secret #notes", status: "published", audience: "members",
                                      public_preview: preview }, headers: auth_headers(creator), as: :json
      expect(response).to have_http_status(:created)
      record = response.parsed_body.fetch("post")
      expect(record["public_preview"]).to eq(preview)
      path = "/api/v1/profiles/maria/posts/#{record.fetch('code')}"
      get path
      expect(response.parsed_body["post"]).to include("locked" => true, "caption" => nil, "tags" => [], "public_preview" => preview)
      get "/api/v1/profiles/maria/posts"
      expect(response.parsed_body["posts"].sole).to include("public_preview" => preview, "text_preview" => nil)
      expect(response.body).not_to include("Secret")
      edit = "/api/v1/posts/#{record.fetch('id')}"
      patch edit, params: { public_preview: "x" * 161 }, headers: auth_headers(creator), as: :json
      expect(response).to have_http_status(:unprocessable_content)
      patch edit, params: { audience: "public" }, headers: auth_headers(creator), as: :json
      expect(Post.find(record["id"]).public_preview).to be_nil
    end

    it "offers monthly support without tiers only while the creator can accept payments" do
      record = publish_post(profile, photos: 0, caption: "Keep private", audience: "members")
      path = "/api/v1/profiles/maria/posts/#{record.code}"
      get path
      body = response.parsed_body["post"]
      expect(body["public_preview"]).to be_nil
      expect(response.body).not_to include("Keep private")
      expect(body["join"]).to include("tier_id" => nil, "interval" => "month", "price_cents" => profile.support_page.unit_price_cents)
      profile.support_page.update!(enabled: false)
      get path
      expect(response.parsed_body["post"]).to include("locked" => true, "join" => nil)
    end

    it "filters exclusives before pagination and keeps tier access rules on that grid" do
      record = members_post(min_tier: tier)
      publish_post(profile)
      get "/api/v1/profiles/maria"
      expect(response.parsed_body["exclusives_count"]).to eq(1)
      path = "/api/v1/profiles/maria/posts?audience=members"
      get path
      expect(response.parsed_body["posts"].sole).to include("code" => record.code, "locked" => true)
      expect(response.body).not_to include("media/private")
      create_membership(profile, member: fan, tier: tier)
      get path, headers: auth_headers(fan)
      expect(response.parsed_body["posts"].sole).to include("code" => record.code, "locked" => false)
      expect(response.body).to include("?sig=")
    end

    it "moves the photos to private keys and deletes the public copies" do
      record = members_post
      photo = record.photos.first

      expect(photo.visibility).to eq("private")
      expect(photo.variants.values.pluck("key")).to all(start_with("media/private/"))
      expect(dir.glob("public/**/*.webp")).to be_empty
      expect(photo.url("w1080")).to include("?sig=")

      patch "/api/v1/posts/#{record.id}", params: { audience: "public" }, headers: auth_headers(creator), as: :json
      expect(photo.reload.visibility).to eq("public")
      expect(dir.glob("private/**/*.webp")).to be_empty
    end

    it "shows visitors the blur and the way in, never the photo or the words" do
      record = members_post(min_tier: tier)

      get "/api/v1/profiles/maria/posts/#{record.code}"
      body = response.parsed_body["post"]
      expect(body).to include("locked" => true, "caption" => nil, "tags" => [])
      expect(body["photos"].first).to include("src" => nil, "srcset" => nil, "placeholder" => "data:image/webp;base64,AAAA")
      expect(body["join"]).to include("tier_id" => tier.id, "name" => "Inner circle", "price_cents" => 500)
      expect(response.body).not_to include("media/private")

      get "/api/v1/profiles/maria"
      tile = response.parsed_body.dig("grid", "posts").first
      expect(tile).to include("locked" => true, "members_only" => true)
      expect(tile.dig("cover", "src")).to be_nil
    end

    it "opens for members whose membership reaches the post's tier, and for the creator" do
      record = members_post(min_tier: tier)
      member = create_membership(profile, tier: tier).member
      cheaper = create_membership(profile, amount_cents: 300).member

      get "/api/v1/profiles/maria/posts/#{record.code}", headers: auth_headers(member)
      body = response.parsed_body["post"]
      expect(body).to include("locked" => false, "caption" => "Studio secrets")
      expect(body["photos"].first["src"]).to include("/media-dev/private/").and include("?sig=")

      get "/api/v1/profiles/maria/posts/#{record.code}", headers: auth_headers(cheaper)
      expect(response.parsed_body["post"]).to include("locked" => true, "viewer_membership_id" => profile.memberships.find_by!(member: cheaper).id)

      get "/api/v1/profiles/maria/posts/#{record.code}", headers: auth_headers(creator)
      expect(response.parsed_body.dig("post", "locked")).to be(false)
    end

    it "keeps a post at a retired tier's price, and offers only a tier that still opens it" do
      gold = create_tier(profile, name: "Gold", price_cents: 1_000)
      record = members_post(min_tier: gold)

      delete "/api/v1/membership_tiers/#{gold.id}", headers: auth_headers(creator)
      expect(gold.reload.active).to be(false)
      expect(record.reload.min_tier_id).to eq(gold.id)

      create_tier(profile, name: "Silver", price_cents: 500)
      get "/api/v1/profiles/maria/posts/#{record.code}"
      expect(response.parsed_body["post"]).to include("locked" => true, "join" => nil)

      platinum = profile.membership_tiers.new(name: "Platinum", price_cents: 2_000, interval: "month", currency: "USD")
      platinum.save!(validate: false)
      get "/api/v1/profiles/maria/posts/#{record.code}"
      expect(response.parsed_body.dig("post", "join")).to include("tier_id" => platinum.id, "name" => "Platinum")

      # Bringing Gold back counts against the plan like a new tier.
      patch "/api/v1/membership_tiers/#{gold.id}", params: { active: true }, headers: auth_headers(creator), as: :json
      expect(response).to have_http_status(:unprocessable_content)
      expect(gold.reload.active).to be(false)
    end

    it "serves a members-only photo only with a valid signed address" do
      record = members_post
      photo = record.photos.first
      signed = photo.url("w1080")
      path = signed.split("?").first

      get path
      expect(response).to have_http_status(:forbidden)

      get "#{path}?sig=#{signed.split('sig=').last.reverse}"
      expect(response).to have_http_status(:forbidden)

      get signed
      expect(response).to have_http_status(:ok)

      travel 2.hours do
        get signed
        expect(response).to have_http_status(:forbidden)
      end
    end

    it "shares no photo or caption in link previews" do
      record = members_post

      get "/@maria/p/#{record.code}", headers: { "Accept" => "*/*" }
      expect(response.body).to include("A members-only post by")
      expect(response.body).not_to include("og:image\" content=\"http")
      expect(response.body).not_to include("Studio secrets")

      get "/api/v1/profiles/maria/posts/#{record.code}/share.jpg"
      expect(response).to have_http_status(:not_found)
    end

    it "emails the members it's for, once, and lets them stop" do
      member = create_membership(profile, tier: tier)
      muted = create_membership(profile, tier: tier, notify_posts: false)
      gone = create_membership(profile, tier: tier, status: "canceled")
      ActionMailer::Base.deliveries.clear

      record = perform_enqueued_jobs { members_post(min_tier: tier) }
      MemberPostEmailJob.perform_now(record.id)

      recipients = ActionMailer::Base.deliveries.map(&:to).flatten
      expect(recipients).to eq([ member.member.email ])
      expect(recipients).not_to include(muted.member.email, gone.member.email)

      mail = ActionMailer::Base.deliveries.last
      stop = mail.header["List-Unsubscribe"].to_s[/<(.+)>/, 1]
      token = stop.split("/members/emails/").last

      get "/members/emails/#{token}"
      expect(response.body).to include("Stop emails about new posts?")
      expect(member.reload.notify_posts).to be(true)

      post "/members/emails/#{token}"
      expect(response).to have_http_status(:ok)
      expect(member.reload.notify_posts).to be(false)
    end

    # A failure part way used to leave the post marked as notified, so the
    # retry skipped everyone the first run hadn't reached.
    it "picks up where it stopped after a failure, skipping nobody and sending nobody two" do
      members = Array.new(3) { create_membership(profile, tier: tier) }
      allow(MemberPostEmailJob).to receive(:perform_later) # run it by hand below
      record = members_post(min_tier: tier)
      ActionMailer::Base.deliveries.clear
      failed = false
      # Queuing the second member's email fails, once.
      allow(MembershipMailer).to receive(:with).and_wrap_original do |original, params|
        if params[:membership_id] == members.second.id && !failed
          failed = true
          raise ActiveRecord::ConnectionTimeoutError, "database busy"
        end
        original.call(params)
      end

      expect { MemberPostEmailJob.perform_now(record.id) }.to raise_error(ActiveRecord::ConnectionTimeoutError)
      expect(record.reload.members_notified_at).to be_nil
      expect(record.members_notified_through).to eq(members.first.id)

      MemberPostEmailJob.perform_now(record.id) # Sidekiq's retry

      emails = members.map { |membership| membership.member.email }
      sent = ActionMailer::Base.deliveries.map(&:to).flatten
      expect(sent.tally.values_at(*emails)).to eq([ 1, 1, 1 ])
      expect(record.reload.members_notified_at).to be_present

      expect { MemberPostEmailJob.perform_now(record.id) } # once done, never again
        .not_to change(ActionMailer::Base.deliveries, :size)
    end
  end

  describe "the fee ladder" do
    it "moves each member's fee to the creator's plan, once a day" do
      membership = create_membership(profile, platform_fee_bps: 500)
      allow(PlanEntitlements).to receive(:support_fee).and_return({ bps: 300 })
      expect(Stripe::Subscription).to receive(:update)
        .with(membership.stripe_subscription_id, { application_fee_percent: 3.0 }, { stripe_account: account_of(profile) })

      MembershipFeeSyncJob.new.perform
      MembershipFeeSyncJob.new.perform

      expect(membership.reload.platform_fee_bps).to eq(300)
    end
  end
end
