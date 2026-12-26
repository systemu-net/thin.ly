module Api
  module V1
    # The following feed (CREATOR_PAGES.md §3, phase 4): new posts from the
    # creators this person follows or is a member of, newest first, ten at a
    # time. Public pages with posts on only. A members-only post shows as it
    # would on the page: open to members who reach its tier, otherwise its blur.
    # Each post brings its creator's Support card as `author.support` (null
    # when they aren't taking support), so it can be supported from here.
    #
    #   GET /api/v1/feed?cursor=   → { posts: [full post], next_cursor, following }
    class FeedController < ApplicationController
      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!

      PAGE = 10

      def index
        followed = Follow.where(follower_id: current_user.id).pluck(:profile_id)
        ids = followed | Membership.current.where(member_user_id: current_user.id).pluck(:profile_id)
        profile_ids = Profile.where(id: ids).public_profiles.select(&:posts_enabled?).map(&:id)

        scope = Post.published.where(profile_id: profile_ids).newest_first
                    .includes(:photos, :min_tier, link: :custom_domain, profile: :user)
        after = PublicPosts.decode(params[:cursor])
        scope = scope.where("(posts.published_at, posts.id) < (?, ?)", after[0], after[1]) if after
        rows, cursor = CursorPaging.page(scope.limit(PAGE + 1).to_a, PAGE) { |last| PublicPosts.encode(last) }

        batch = EngagementBatch.new(rows, current_user)
        states = Engagement.states_for(rows, current_user)
        reactions = Engagement.reaction_counts_for(rows)
        profiles = rows.map(&:profile).uniq
        VerifiedBadges.preload(profiles)
        cards = SupportPayments::PublicBlock.cards_for(profiles)
        # Only all-member and retired-tier posts need a search for a qualifying tier.
        offers = rows.select do |post|
          cards.key?(post.profile_id) && !post.min_tier&.active? && !batch.access_for(post.profile).can_see?(post)
        end
        ActiveRecord::Associations::Preloader.new(records: offers.map(&:profile).uniq, associations: :membership_tiers).call
        render json: {
          posts: rows.map do |post|
            shown = PostPresenter.full(post, profile: post.profile, access: batch.access_for(post.profile),
                                             support: cards[post.profile_id], reactions: reactions.fetch(post.id, {}),
                                             state: states[post.id], comment_rule: batch.engagement_for(post).comment_rule)
            shown[:author][:support] = cards[post.profile_id]
            shown
          end,
          next_cursor: cursor,
          following: followed.size
        }
      end
    end
  end
end
