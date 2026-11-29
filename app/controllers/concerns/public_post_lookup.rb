# Finding a post the way a visitor reaches it: by the page's handle and the
# post's code (CREATOR_PAGES.md §1). Only published posts of pages this
# visitor may see (a private page only by its owner), with posts switched on;
# anything else is simply not found.
module PublicPostLookup
  extend ActiveSupport::Concern

  private

  def set_profile
    @profile = Profile.includes(:user).find_by_handle(params[:handle])
    render json: { error: "Not found" }, status: :not_found unless PublicPosts.visible_to?(@profile, current_user)
  end

  def set_post
    @post = PublicPosts.find(@profile, params[:code])
    render json: { error: "This post isn't here anymore." }, status: :not_found unless @post
  end

  def access = @access ||= PostAccess.new(@profile, current_user)
  def engagement = @engagement ||= PostEngagement.new(@post, current_user, access: access)
end
