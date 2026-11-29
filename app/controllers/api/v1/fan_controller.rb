module Api
  module V1
    # A fan's own corner (CREATOR_PAGES.md, phase 1): the creators they have
    # supported, and the way to make a page of their own. Phase 4 adds the
    # pages they follow (the feed itself is FeedController). Creators use it
    # too, from "Following & saved".
    #
    #   GET  /api/v1/fan/home
    #   POST /api/v1/fan/become_creator
    class FanController < ApplicationController
      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!

      def home
        render json: { user: FanAccounts.user_json(current_user), creators: supported_creators, following: followed_creators }
      end

      def become_creator
        user = current_user.become_creator!
        render json: { user: FanAccounts.user_json(user.reload) }, status: :ok
      rescue Stripe::StripeError => e
        Rails.logger.warn("[fan #{current_user.id}] become_creator: #{e.class}: #{e.message}")
        render json: { error: "We couldn't finish setting up your page. Try again in a minute." }, status: :bad_gateway
      end

      private

      # The pages they follow, newest follow first, public ones only (a page
      # that went private comes back if it opens again).
      def followed_creators
        current_user.follows.newest_first.includes(profile: :user).limit(500).filter_map do |follow|
          profile = follow.profile
          next unless profile.is_public?

          {
            handle: profile.handle,
            display_name: profile.display_name.presence || profile.handle,
            avatar_url: profile.user.avatar.present? ? profile.user.avatar.url : nil,
            accent: profile.accent,
            followed_at: follow.created_at.iso8601
          }
        end
      end

      # Everyone they supported: while signed in, or earlier as a guest with
      # the same email (which they have just proved is theirs).
      def supported_creators
        scope = Support.paid.where(supporter_user_id: current_user.id)
                       .or(Support.paid.where("lower(supports.supporter_email) = ?", current_user.email.downcase))
        rows = scope.group(:profile_id).pluck(:profile_id, Arel.sql("count(*)"), Arel.sql("max(paid_at)"))
        profiles = Profile.where(id: rows.map(&:first)).includes(:user).index_by(&:id)

        rows.sort_by { |_id, _count, last| -last.to_i }.filter_map do |profile_id, count, last|
          profile = profiles[profile_id]
          next unless profile&.is_public?

          {
            handle: profile.handle,
            display_name: profile.display_name.presence || profile.handle,
            avatar_url: profile.user.avatar.present? ? profile.user.avatar.url : nil,
            accent: profile.accent,
            supports: count,
            last_supported_at: last&.iso8601
          }
        end
      end
    end
  end
end
