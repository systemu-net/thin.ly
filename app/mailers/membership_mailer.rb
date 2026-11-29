# Memberships (CREATOR_PAGES.md, phase 3):
#   welcome     to the new member, with the tier's welcome note
#   new_member  to the creator (their "new supporter" email setting covers it)
#   new_post    to each member a members-only post is for
class MembershipMailer < ApplicationMailer
  # "Make this monthly" has no tier to welcome anyone to, hence two wordings.
  def welcome
    load_membership
    @note = @membership.tier&.welcome_note.presence
    @headline = monthly? ? "Thank you for supporting #{@creator_name} every month" : "Welcome to #{@membership.label}"
    mail to: @membership.member.email, subject: monthly? ? @headline : "#{@headline} — #{@creator_name}"
  end

  def new_member
    load_membership
    @member_name = @membership.member.profile&.display_name.presence || "Someone"
    @name = @creator_name
    @headline = monthly? ? "#{@member_name} now supports you every month" : "#{@member_name} joined #{@membership.label}"
    mail to: @membership.profile.user.email, subject: "#{@headline} — #{@price}"
  end

  def new_post
    load_membership
    @post = @membership.profile.posts.find(params[:post_id])
    @stop_url = "#{@origin}/members/emails/#{MemberEmails.token_for(@membership)}"
    headers["List-Unsubscribe"] = "<#{@stop_url}>"
    headers["List-Unsubscribe-Post"] = "List-Unsubscribe=One-Click"
    mail to: @membership.member.email, subject: "New for members from #{@creator_name}"
  end

  private

  def monthly? = @membership.kind == "monthly"

  def load_membership
    @membership = Membership.includes(:tier, profile: :user, member: :profile).find(params[:membership_id])
    @profile = @membership.profile
    @creator_name = @profile.display_name.presence || "@#{@profile.handle}"
    @origin = SalesMessages.app_origin
    @price = "#{SupportPayments.money(@membership.amount_cents, @membership.currency)}/#{@membership.interval == 'year' ? 'year' : 'month'}"
  end
end
