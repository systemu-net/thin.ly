module Api
  module V1
    # Someone's saved posts (CREATOR_PAGES.md §3, phase 4), newest save
    # first, 24 at a time. Posts that are gone or out of sight (archived, a
    # private page, posts switched off) drop out of the list; a members-only
    # post they can no longer open shows its blur.
    #
    #   GET /api/v1/saved?cursor=   → { posts: [{ saved_at, handle, display_name, avatar_url, tile }], next_cursor }
    class SavedController < ApplicationController
      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!

      PAGE = 24

      def index
        scope = current_user.post_saves.newest_first
                            .joins(post: :profile).merge(Post.published).merge(Profile.public_profiles)
                            .includes(post: [ :photos, :min_tier, { profile: :user } ])
        after = CursorPaging.decode(params[:cursor])
        scope = scope.where("(post_saves.created_at, post_saves.id) < (?, ?)", after[0], after[1]) if after
        rows, cursor = CursorPaging.page(scope.limit(PAGE + 1).to_a, PAGE) { |last| CursorPaging.encode(last.created_at, last.id) }
        rows = rows.select { |save| save.post.profile.posts_enabled? }

        batch = EngagementBatch.new(rows.map(&:post), current_user)
        render json: {
          posts: rows.map do |save|
            post = save.post
            profile = post.profile
            avatar = profile.user.avatar
            {
              saved_at: save.created_at.iso8601,
              handle: profile.handle,
              display_name: profile.display_name.presence || profile.handle,
              avatar_url: avatar.present? ? avatar.url : nil,
              tile: PostPresenter.tile(post, access: batch.access_for(profile))
            }
          end,
          next_cursor: cursor
        }
      end
    end
  end
end
