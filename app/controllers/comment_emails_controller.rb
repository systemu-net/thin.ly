# Stopping the email about comments and replies from the link in it — no
# sign-in (phase 4).
#
# As with the members' post emails, opening the link shows a button rather
# than stopping on the spot (mail scanners open links); mail apps that support
# one-click unsubscribe (RFC 8058) POST straight here and get a 200.
class CommentEmailsController < ActionController::Base
  skip_forgery_protection
  layout false

  before_action :find_user

  # GET /email/comments/:token
  def show
    @state = ActivityEmails.wanted_by?(@user) ? :confirm : :off
  end

  # POST /email/comments/:token — the button (confirm=1), "turn back on"
  # (resume=1), or a mail app's one-click request.
  def create
    if params[:resume] == "1"
      ActivityEmails.set_wanted!(@user, true)
      @state = :on
      return render(:show)
    end

    ActivityEmails.set_wanted!(@user, false)
    return head(:ok) unless params[:confirm] == "1"

    @state = :off
    render :show
  end

  private

  def find_user
    @token = params[:token].to_s
    @user = ActivityEmails.user_for(@token)
    return if @user

    @state = :invalid
    render :show, status: :not_found
  end
end
