# == Schema Information
#
# Table name: users
#
#  id                        :bigint           not null, primary key
#  activity_email_due_at     :datetime
#  activity_emailed_at       :datetime
#  avatar                    :string
#  avatar_uploaded_at        :datetime
#  email                     :string           default(""), not null
#  email_preferences         :jsonb            not null
#  email_verified_at         :datetime
#  encrypted_password        :string           default(""), not null
#  first_click_at            :datetime
#  getting_started_hidden_at :datetime
#  jti                       :string           not null
#  last_country              :string
#  last_seen_at              :datetime
#  last_weekly_results_at    :datetime
#  onboarding                :string           default("creator"), not null
#  provider                  :string
#  remember_created_at       :datetime
#  reset_password_sent_at    :datetime
#  reset_password_token      :string
#  role                      :string           default("member"), not null
#  signup_attribution        :jsonb
#  signup_product            :string           default("thinly"), not null
#  terms_accepted            :boolean          default(FALSE), not null
#  terms_accepted_at         :datetime
#  terms_accepted_version    :string
#  uid                       :string
#  created_at                :datetime         not null
#  updated_at                :datetime         not null
#  levelcode_stripe_id       :string
#  stripe_id                 :string
#
# Indexes
#
#  index_users_on_email                 (email) UNIQUE
#  index_users_on_jti                   (jti) UNIQUE
#  index_users_on_last_seen_at          (last_seen_at)
#  index_users_on_levelcode_stripe_id   (levelcode_stripe_id)
#  index_users_on_onboarding            (onboarding)
#  index_users_on_provider_and_uid      (provider,uid) UNIQUE
#  index_users_on_reset_password_token  (reset_password_token) UNIQUE
#
class User < ApplicationRecord
  include Devise::JWT::RevocationStrategies::JTIMatcher
  include UserNotifier
  # Include default devise modules. Others available are:
  # :confirmable, :lockable, :timeoutable, :trackable and :omniauthable
  devise :database_authenticatable, :registerable,
         :recoverable, :rememberable, :validatable,
         :jwt_authenticatable, jwt_revocation_strategy: self

  has_many :links, dependent: :destroy
  has_many :link_campaigns, dependent: :destroy
  has_many :qr_codes, dependent: :destroy
  has_many :subscriptions, dependent: :destroy
  has_many :plans, through: :subscriptions
  has_many :brand_pages, dependent: :destroy
  has_many :credit_wallets, dependent: :destroy
  has_many :usage_events, dependent: :destroy
  has_one :profile, dependent: :destroy
  has_many :profile_photos, dependent: :destroy
  has_many :tracking_pixels, dependent: :destroy
  # Own domains for short links (go.yourbrand.com) — CUSTOM_DOMAINS.md.
  has_many :custom_domains, dependent: :destroy
  has_many :api_keys, dependent: :destroy
  has_many :copilot_runs, dependent: :delete_all
  # thin.ly Support. The profile above already takes its support page (and that
  # page's supports) with it; these two cover the rows that hang off the user.
  has_one :creator_account, dependent: :destroy
  has_many :supports, dependent: :delete_all
  has_many :purchases, class_name: "ShopOrder", foreign_key: :buyer_id, inverse_of: :buyer, dependent: :nullify

  # Creator pages, phase 1 (CREATOR_PAGES.md). What this person gave other
  # creators while signed in; the rows stay with the creator who received them.
  has_many :supports_given, class_name: "Support", foreign_key: :supporter_user_id,
                            inverse_of: :supporter_user, dependent: :nullify
  has_many :sign_in_links, dependent: :delete_all
  has_many :notifications, foreign_key: :recipient_id, inverse_of: :recipient, dependent: :delete_all
  has_many :blocks_made, class_name: "Block", foreign_key: :blocker_id, inverse_of: :blocker, dependent: :delete_all
  has_many :blocks_received, class_name: "Block", foreign_key: :blocked_id, inverse_of: :blocked, dependent: :delete_all
  has_many :reports_made, class_name: "Report", foreign_key: :reporter_id, inverse_of: :reporter, dependent: :nullify
  # Each photo removes its files from storage when it goes.
  has_many :media_assets, dependent: :destroy
  # Creator pages, phase 3: memberships this person holds with creators. The
  # subscriptions themselves live on each creator's Stripe account.
  has_many :memberships_held, class_name: "Membership", foreign_key: :member_user_id,
                              inverse_of: :member, dependent: :destroy
  # Phase 4: the pages they follow, the posts they liked and saved, and what
  # they wrote. All go with the account; SocialCounts puts the counts right.
  has_many :follows, foreign_key: :follower_id, inverse_of: :follower, dependent: :delete_all
  has_many :post_likes, dependent: :delete_all
  # (Rails would singularize "saves" to "safe".)
  has_many :post_saves, class_name: "PostSave", dependent: :delete_all
  has_many :comments, dependent: :delete_all
  before_destroy :forget_social_activity, prepend: true
  after_commit :settle_social_counts, on: :destroy

  # These three have a foreign key to users but had no association here, so
  # `user.destroy` died on a PG::ForeignKeyViolation instead of cleaning up —
  # one table at a time, since the first violation aborts the transaction.
  #
  # The `dependent:` choice follows each column's own nullability, which is the
  # schema stating whether the row is meant to outlive the user:
  #   auth_events.user_id          nullable  -> nullify, keep the security trail
  #   link_governance_logs.user_id nullable  -> nullify, keep the audit trail
  #   usage_feedbacks.user_id      NOT NULL  -> destroy, it cannot be orphaned
  #
  # Nullifying rather than deleting also means a GDPR-style erasure keeps the
  # "someone authenticated / someone changed this link" record while dropping the
  # link to the person.
  has_many :auth_events, dependent: :nullify
  has_many :link_governance_logs, dependent: :nullify
  has_many :usage_feedbacks, dependent: :destroy
  # Revenue history outlives the person (the FK nullifies too): last month's
  # churn must not shrink because the customer later deleted their account.
  has_many :account_events, dependent: :nullify

  mount_uploader :avatar, AvatarUploader

  before_validation :generate_default_avatar, on: :create, if: -> { avatar.blank? }
  before_save :record_avatar_change, if: :will_save_change_to_avatar?
  before_validation :stamp_terms_acceptance, on: :create
  # `before_create`, NOT `before_validation`: this reaches out to Stripe, and a
  # `before_validation` hook fires even when the record is about to be REJECTED.
  # Every failed signup therefore left a real, billable Stripe customer behind with
  # no `users` row pointing at it. That was not hypothetical — `terms_accepted`
  # below is validated `on: :create`, and while the LevelCode Google flow omitted
  # the flag it rejected every new signup, minting one orphan customer per attempt.
  #
  # `before_create` runs only once validation has passed, and still runs before the
  # INSERT, so `stripe_id` is part of the initial row and `create_default_subscription`
  # (before_commit) still sees it. Nothing validates `stripe_id`, and the column is
  # nullable, so nothing depends on it being set at validation time.
  #
  # This narrows the orphan window rather than closing it absolutely: the call sits
  # inside the create transaction, so a Stripe success followed by a failed INSERT
  # (a unique-email race, say) can still orphan a customer. That is a far smaller
  # target than "every rejected signup", and the alternative — creating the customer
  # after commit — would need a second write and leave `stripe_id` nil for the
  # subscription callback.
  before_create :create_stripe_customer
  before_commit :create_default_subscription, on: :create
  after_commit :create_default_campaign, on: :create
  after_commit :create_default_profile, on: :create
  after_commit :delete_stripe_customer, on: :destroy

  # Persisted column `terms_accepted` records explicit acceptance of terms.
  # Validate terms acceptance on signup — require boolean `true` on create.
  validates :terms_accepted,
            acceptance: { accept: true, message: "must be accepted" },
            on: :create

  # "creator": the link product and a public page (everyone before phase 1).
  # "fan": signed up from a creator's page to support, follow or report. A fan
  # has a private profile and no links, campaign or Stripe customer, and is
  # left out of the sales lists, until they choose to make a page
  # (#become_creator!). CREATOR_PAGES.md, phase 1.
  ONBOARDINGS = %w[creator fan].freeze
  validates :onboarding, inclusion: { in: ONBOARDINGS }
  scope :creators, -> { where.not(onboarding: "fan") }

  # The name someone gave when signing up (Google's, or typed). Used once, for
  # the profile's display name.
  attr_accessor :signup_name
  # The @name they claimed before signing up (the homepage's "claim your page"
  # box). Optional, and used once: see #create_default_profile.
  attr_accessor :signup_handle

  def fan? = onboarding == "fan"

  # Whether this person has shown the email on the account is theirs: a sign-in
  # link or code sent to it, a password reset through it, or Google or GitHub
  # vouching for it. Password signup alone doesn't (Devise's confirmable is
  # off). Guest supports made with an email count as theirs only once it's
  # verified (Support.by_supporter), and changing the email clears it.
  def email_verified? = email_verified_at.present?

  # `address` is the one that was proved; it must still be the account's.
  def verify_email!(address = email)
    return self if email_verified? || !persisted? || !email.to_s.casecmp?(address.to_s)

    update_column(:email_verified_at, Time.current)
    self
  end

  before_update(if: :will_save_change_to_email?) { self.email_verified_at = nil }
  after_update :withdraw_brand_claims, if: :saved_change_to_email?

  # Which product someone signed up through (thin.ly or LevelCode Cloud).
  SIGNUP_PRODUCTS = %w[thinly levelcode].freeze
  validates :signup_product, inclusion: { in: SIGNUP_PRODUCTS }

  def levelcode_signup? = signup_product == "levelcode"

  GOOGLE_PROVIDER = "google_oauth2".freeze
  # Bump this when the Terms of Service / Privacy Policy / User Policy change.
  # Stored on the user record so we have an audit trail of which version each
  # user accepted, and can detect stale acceptances to re-prompt.
  TERMS_VERSION = "2026-05-10".freeze

  # Find or create a user from a verified Google ID token payload.
  # Auto-links by email only when Google asserts the email is verified.
  # `onboarding:`, `handle:` (the @name they claimed) and `product:` only shape
  # a NEW account ("fan" when they signed up from a creator's page, "levelcode"
  # when through LevelCode); an existing account keeps what it is.
  def self.from_google(payload, terms_accepted: nil, onboarding: nil, handle: nil, product: "thinly")
    return nil unless payload && payload["email_verified"]

    uid = payload["sub"].to_s
    email = payload["email"].to_s.downcase

    user = find_by(provider: GOOGLE_PROVIDER, uid: uid) || find_by(email: email)

    if user
      user.update(provider: GOOGLE_PROVIDER, uid: uid) if user.uid.blank?
    else
      user = create(
        provider: GOOGLE_PROVIDER,
        uid: uid,
        email: email,
        password: Devise.friendly_token[0, 20],
        terms_accepted: ActiveModel::Type::Boolean.new.cast(terms_accepted) || false,
        onboarding: onboarding.to_s == "fan" ? "fan" : "creator",
        signup_product: product,
        signup_name: payload["name"].to_s.squish.first(60).presence,
        signup_handle: handle
      )
    end
    # Google has verified this address (checked above).
    user.verify_email!(email)
  end

  # A fan decides to make their own page: everything a creator gets at signup,
  # now. Stripe first and outside the transaction (the same reasoning as
  # #create_stripe_customer): if Stripe fails, nothing here has changed.
  def become_creator!
    return self unless fan?

    # Kept even if the rest fails: a retry reuses the same customer.
    update_columns(new_stripe_customer_columns(Stripe::Customer.create(email: email).id)) if stripe_id.blank?
    transaction do
      self.onboarding = "creator"
      save!
      subscriptions.where(customer_id: nil).update_all(customer_id: stripe_id) if stripe_id.present?
      create_default_campaign
      if profile
        profile.update!(privacy: profile.privacy.to_h.merge("is_public" => true))
      else
        create_default_profile
      end
    end
    send_created_email
    FirstWeek.welcome!(self)
    self
  end

  # Application roles. `member` is the default; `admin` unlocks staff-only
  # surfaces (SPEC §6 — replaces the hard-coded jbuilder role). `sales` is a
  # member of the sales team: it opens the sales cockpit and nothing else that
  # an admin can see. Assigned from the console: `user.update!(role: "sales")`.
  ROLES = %w[member sales admin].freeze

  def admin?
    role == "admin"
  end

  def member?
    role == "member"
  end

  def sales?
    role == "sales"
  end

  # Sales and admins work the cockpit.
  def staff?
    admin? || sales?
  end

  # The thin.ly (link product) subscription; LevelCode Cloud keeps its own.
  def thinly_subscription
    subscriptions.find { |subscription| subscription.product == RevenueLedger::PRODUCT }
  end

  def retrieve_stripe_customer
    Stripe::Customer.retrieve(stripe_id)
  end

  def plan
    @plan ||= plans.first
  end

  def subscribed?
    subscriptions.where(status: "active").any?
  end

  # On a paid plan -> earns the blue Premium badge, not an organization identity. True when there
  # is an active subscription or the current plan isn't the free tier.
  def verified_member?
    return true if subscribed?

    name = plan&.name.to_s.downcase
    name.present? && name != "free"
  end

  private

  def withdraw_brand_claims
    BrandClaim.withdraw_for!(profile) if profile
  end

  # Before the rows go: the notices that quote what they wrote, and which of
  # everyone else's posts and pages they counted on — re-counted once the
  # account is gone.
  def forget_social_activity
    SocialNotices.forget_user!(self)
    @social_touched = SocialCounts.touched_by(self)
  end

  def settle_social_counts
    SocialCounts.refresh!(**@social_touched) if @social_touched
  end

  def create_stripe_customer
    # A fan buys nothing from thin.ly; the customer is made if they become a creator.
    # A LevelCode signup gets LevelCode's own customer at its first checkout
    # (Levelcode::StripeCustomer), never a thin.ly one.
    return if fan? || levelcode_signup? || stripe_id.present?

    assign_attributes(new_stripe_customer_columns(Stripe::Customer.create(email: email).id))
  end

  # A customer made while the products still share one Stripe account lives in
  # the account LevelCode keeps, so it is LevelCode's customer too.
  def new_stripe_customer_columns(customer_id)
    columns = { stripe_id: customer_id }
    columns[:levelcode_stripe_id] = customer_id if levelcode_stripe_id.blank? && !StripeAccounts.split?
    columns
  end

  # Best-effort Stripe cleanup, run AFTER the database transaction commits.
  #
  # It used to be `after_destroy`, which runs INSIDE the transaction, and that had
  # two failure modes now that deleting a user actually reaches this callback:
  #
  #   * `stripe_id` is nullable, so `Stripe::Customer.retrieve(nil)` raised and
  #     rolled the whole deletion back — a user without a Stripe customer could
  #     not be deleted at all. Any other Stripe error (network, revoked key, a
  #     customer already removed in the dashboard) did the same.
  #   * It deleted the customer BEFORE the transaction committed, so a later
  #     rollback left a live row pointing at a customer that no longer existed.
  #
  # Now it is guarded, and errors are logged rather than raised: by this point the
  # row is already gone, so raising would report a failure for a deletion that
  # succeeded. An orphaned Stripe customer is the smaller problem, and the log
  # names the one to clean up.
  def delete_stripe_customer
    delete_thinly_stripe_customer
    delete_levelcode_stripe_customer
  end

  def delete_thinly_stripe_customer
    return if stripe_id.blank?

    retrieve_stripe_customer.delete
  rescue Stripe::StripeError => e
    Rails.logger.warn(
      "[user #{id}] Stripe customer #{stripe_id} was not deleted: #{e.class}: #{e.message}"
    )
  end

  # LevelCode's customer, in LevelCode's account. Before the split it is usually
  # the same customer as thin.ly's, already deleted above.
  def delete_levelcode_stripe_customer
    return if levelcode_stripe_id.blank?
    return if levelcode_stripe_id == stripe_id && !StripeAccounts.split?

    Stripe::Customer.retrieve(levelcode_stripe_id, StripeAccounts.levelcode_opts).delete
  rescue Stripe::StripeError => e
    Rails.logger.warn(
      "[user #{id}] LevelCode Stripe customer #{levelcode_stripe_id} was not deleted: #{e.class}: #{e.message}"
    )
  end

  def create_default_subscription
    return if subscriptions.any?

    User.transaction do
      subscriptions.create(
        customer_id: stripe_id
      )
    end
  end

  def create_default_campaign
    return if fan?

    link_campaigns.find_or_create_by!(default: true) do |campaign|
      campaign.name = "Default"
      campaign.description = "Default campaign"
      campaign.state = "active"
    end
  end

  # Give every new user a public profile with a unique, non-reserved handle:
  # the one they claimed before signing up if they can still have it,
  # otherwise one derived from their email local-part. The owner can rename
  # it later.
  def create_default_profile
    return if profile.present?

    base = email.to_s.split("@").first.presence || "user#{id}"
    # Don't put a protected mailbox name in the header of a new public page.
    name = signup_name.presence || (base unless HandlePolicy.restriction(HandlePolicy.normalize(base)))
    if fan?
      # Private, and a handle with a short random tail, so a fan never takes a
      # name a creator may want (a claimed one included). They can rename it
      # when they make a page.
      handle = Profile.generate_unique_handle(base, fan: true)
      create_profile!(handle: handle, display_name: name, privacy: Profile::DEFAULT_PRIVACY.merge("is_public" => false))
    else
      create_claimed_profile(name) ||
        create_profile!(handle: Profile.generate_unique_handle(base), display_name: name)
    end
  end

  # The profile at the handle they claimed, checked like a rename (Profile's
  # validations), or nil. Taken since they checked, reserved or malformed,
  # or lost to someone signing up with the same name at the same moment (the
  # unique index): the generated handle is used instead, without a word,
  # because a claim must never be the reason a sign-up fails.
  def create_claimed_profile(name)
    return nil unless signup_handle.is_a?(String) && signup_handle.present?

    create_profile!(handle: signup_handle, display_name: name)
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
    nil
  end

  def stamp_terms_acceptance
    return unless terms_accepted

    self.terms_accepted_at ||= Time.current
    self.terms_accepted_version ||= TERMS_VERSION
  end

  # CarrierWave has written the new identifier, but the old file is still
  # available until commit. Never archive a removal or the starting pattern.
  def record_avatar_change
    archive_previous_avatar if persisted?
    self.avatar_uploaded_at = Time.current if self[:avatar].present? && avatar != @starting_pattern
    self.avatar_uploaded_at = nil if self[:avatar].blank?
  end

  def archive_previous_avatar
    previous = User.lock.select(:id, :avatar, :avatar_uploaded_at).find(id)
    if previous[:avatar] != avatar_in_database
      errors.add(:avatar, "changed in another session. Reload and try again.")
      throw :abort
    end
    return if self[:avatar].blank? || !previous.avatar_uploaded_at?

    unless RequestThrottle.allow?("avatar:replace:#{id}", limit: 20, period: 1.hour.to_i)
      errors.add(:avatar, "has been changed too often. Try again later.")
      throw :abort
    end
    ProfilePhoto.archive!(previous)
  rescue ProfilePhoto::StorageError
    errors.add(:avatar, "could not be saved to photo history. Please try again.")
    throw :abort
  end

  def generate_default_avatar
    return if avatar.present?

    begin
      generator = JdenticonGenerator.new(email)
      self.avatar = generator.generate
      @starting_pattern = avatar
    rescue => e
      Rails.logger.error "Failed to generate avatar for user #{email}: #{e.message}"
      # Don't fail user creation if avatar generation fails
    end
  end
end
