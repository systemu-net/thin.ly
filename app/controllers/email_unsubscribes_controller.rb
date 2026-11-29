# Turning off the weekly results email from the link in it — no sign-in.
#
# Opening the link shows one button rather than unsubscribing on the spot:
# mail security scanners open links in emails, and an automatic GET would
# quietly unsubscribe people who never asked. Mail apps that support one-click
# unsubscribe (RFC 8058) POST straight here and get a 200.
class EmailUnsubscribesController < ActionController::Base
  skip_forgery_protection
  layout false

  before_action :find_user

  # GET /email/unsubscribe/:token
  def show
    @state = WeeklyResults.subscribed?(@user) ? :confirm : :off
  end

  # POST /email/unsubscribe/:token — the button (confirm=1), "turn back on"
  # (resubscribe=1), or a mail app's one-click request.
  def create
    if params[:resubscribe] == "1"
      WeeklyResults.set_subscribed!(@user, true)
      @state = :on
      return render(:show)
    end

    WeeklyResults.set_subscribed!(@user, false)
    return head(:ok) unless params[:confirm] == "1"

    @state = :off
    render :show
  end

  private

  def find_user
    @token = params[:token].to_s
    @user = WeeklyResults.user_for_token(@token)
    return if @user

    @state = :invalid
    request.post? ? head(:not_found) : render(:show, status: :not_found)
  end
end
