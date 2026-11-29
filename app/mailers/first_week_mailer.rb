# The two emails of a new account's first week: a short welcome with the three
# things worth doing first, and the "your link just got its first click" note.
class FirstWeekMailer < ApplicationMailer
  def welcome
    @user = params[:user]
    @name = @user.profile&.display_name.presence || "there"
    @origin = SalesMessages.app_origin
    @handle = @user.profile&.handle
    mail to: @user.email, subject: "Welcome to thin.ly — three things to do first"
  end

  def first_click
    @user = User.find(params[:user_id])
    @link = Link.find_by(id: params[:link_id])
    click = Click.find_by(id: params[:click_id])
    @name = @user.profile&.display_name.presence || "there"
    @origin = SalesMessages.app_origin
    @title = @link&.title.presence || @link&.original_url.to_s.sub(%r{\Ahttps?://}, "").first(60)
    @where = [ click&.city.presence, click&.country_name.presence ].compact.join(", ").presence
    @device = click&.device_type.presence
    mail to: @user.email, subject: "Your thin.ly link just got its first click"
  end
end
