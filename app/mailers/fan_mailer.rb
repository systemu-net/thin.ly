# The emailed way in (SignInLink): a 6-digit code to type on the page they
# came from, and a link for when they open the email on another device.
class FanMailer < ApplicationMailer
  def sign_in
    @link = SignInLink.find(params[:link_id])
    @code = params[:code]
    @url = "#{SalesMessages.app_origin}/sign-in/link?token=#{CGI.escape(params[:token])}"
    @creator = creator_from(@link.return_to)
    @minutes = (SignInLink::LIFETIME / 60).to_i
    subject = @creator ? "#{@code} is your code to continue on @#{@creator.handle}" : "#{@code} is your thin.ly sign-in code"
    mail to: @link.email, subject: subject
  end

  private

  def creator_from(path)
    handle = path.to_s[%r{\A/@([a-z0-9_.\-]+)}i, 1]
    handle && Profile.find_by_handle(handle)&.then { |profile| profile.is_public? ? profile : nil }
  end
end
