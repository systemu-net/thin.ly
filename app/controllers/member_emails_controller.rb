# Stopping the members-only post emails from the link in one — no sign-in.
#
# As with the weekly results email, opening the link shows a button rather
# than stopping on the spot (mail scanners open links); mail apps that support
# one-click unsubscribe (RFC 8058) POST straight here and get a 200.
class MemberEmailsController < ActionController::Base
  skip_forgery_protection
  layout false

  before_action :find_membership

  # GET /members/emails/:token
  def show
    @state = @membership.notify_posts? ? :confirm : :off
  end

  # POST /members/emails/:token — the button (confirm=1), "turn back on"
  # (resume=1), or a mail app's one-click request.
  def create
    if params[:resume] == "1"
      @membership.update!(notify_posts: true)
      @state = :on
      return render(:show)
    end

    @membership.update!(notify_posts: false)
    return head(:ok) unless params[:confirm] == "1"

    @state = :off
    render :show
  end

  private

  def find_membership
    @token = params[:token].to_s
    @membership = MemberEmails.membership_for(@token)
    return if @membership

    @state = :invalid
    render :show, status: :not_found
  end
end
