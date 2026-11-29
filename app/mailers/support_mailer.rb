# "Anna supported you with 3 coffees" — to the creator, the moment a support
# is confirmed (Support#notify_creator!). Before phase 1 of CREATOR_PAGES.md
# creators only found out by opening thin.ly.
class SupportMailer < ApplicationMailer
  PREFERENCE = "new_supporter".freeze

  # On unless they switched it off (Settings → Emails).
  def self.wanted_by?(user)
    user.email_preferences.to_h[PREFERENCE] != false
  end

  def received
    @support = Support.find(params[:support_id])
    @creator = @support.user
    @page = @support.support_page
    @name = @creator.profile&.display_name.presence || "there"
    @origin = SalesMessages.app_origin
    @amount = SupportPayments.money(@support.amount_cents, @support.currency)
    @what = what_they_gave
    @source = @support.source
    mail to: @creator.email, subject: "#{@support.display_name} supported you — #{@what}"
  end

  private

  def what_they_gave
    unit = @page&.unit_name.presence
    return @amount unless unit && @page.unit_price_cents.to_i * @support.quantity == @support.amount_cents

    "#{@support.quantity} #{unit.pluralize(@support.quantity)} (#{@amount})"
  end
end
