# The two notes of "Give $10, get $10": to the customer whose friend just made
# a first payment, and to the friend.
class ReferralMailer < ApplicationMailer
  def rewarded
    @user = params[:user]
    @friend = params[:friend]
    @name = @user.profile&.display_name.presence || "there"
    @friend_name = @friend.profile&.display_name.presence || "A friend"
    @link = Referrals.link_for(@user)
    @credit = "$#{Referrals::CREDIT_CENTS / 100}"
    mail to: @user.email, subject: "#{@friend_name} joined thin.ly — you've earned #{@credit}"
  end

  def welcome_credit
    @user = params[:user]
    @referrer = params[:referrer]
    @name = @user.profile&.display_name.presence || "there"
    @referrer_name = @referrer.profile&.display_name.presence || "@#{@referrer.profile&.handle}"
    @credit = "$#{Referrals::CREDIT_CENTS / 100}"
    @link = Referrals.link_for(@user)
    mail to: @user.email, subject: "#{@credit} off your next thin.ly bill, thanks to #{@referrer_name}"
  end
end
