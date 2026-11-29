# Posts are switched on per creator first, then for everyone
# (CREATOR_PAGES.md §7). Sets @profile to the signed-in creator's page.
module PostsSwitchedOn
  extend ActiveSupport::Concern

  private

  def require_posts
    @profile = current_user.profile
    return if @profile&.posts_enabled? && current_user.onboarding != "fan"

    render json: { error: "Posts aren't switched on for your page yet." }, status: :forbidden
  end
end
