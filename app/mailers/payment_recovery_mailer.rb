# The three notes a customer gets when their card fails: as it happens, three
# days later, and before Stripe's last try. Each says plainly that nothing has
# stopped, what is owed, and offers one button that goes straight to updating
# the card.
class PaymentRecoveryMailer < ApplicationMailer
  helper_method :money

  def first_notice
    prepare
    mail to: @user.email, subject: "Your thin.ly payment didn't go through — your links still work"
  end

  def reminder
    prepare
    mail to: @user.email, subject: "Reminder: update your card to keep thin.ly #{@plan_label}"
  end

  def final_notice
    prepare
    when_text = @next_attempt ? " on #{@next_attempt.strftime("%B %-d")}" : ""
    mail to: @user.email, subject: "Last try#{when_text}: keep your thin.ly #{@plan_label} plan"
  end

  private

  STRIPE_INVOICE_HOSTS = %w[invoice.stripe.com pay.stripe.com].freeze

  def prepare
    @subscription = params[:subscription]
    @user = @subscription.user
    @dunning = @subscription.dunning.to_h
    @plan_label = @subscription.plan&.name.to_s.capitalize.presence || "paid"
    @amount = money(@dunning["amount_cents"])
    @next_attempt = parse_time(@dunning["next_attempt_at"])
    @fix_url = "#{SalesMessages.app_origin}/settings/billing?fix=card"
    @invoice_url = stripe_invoice_url(@dunning["invoice_url"])
    @perks = PlanEntitlements.paid_perks(@user)
    @name = @user.profile&.display_name.presence || "there"
  end

  def money(cents)
    return "your payment" if cents.blank?

    dollars = cents.to_i / 100.0
    dollars == dollars.round ? "$#{dollars.round}" : format("$%.2f", dollars)
  end

  def parse_time(value)
    value.present? ? Time.zone.parse(value.to_s) : nil
  rescue ArgumentError
    nil
  end

  # Only Stripe's own hosted invoice page goes into an email.
  def stripe_invoice_url(value)
    uri = URI.parse(value.to_s)
    uri.is_a?(URI::HTTPS) && STRIPE_INVOICE_HOSTS.include?(uri.host) ? uri.to_s : nil
  rescue URI::InvalidURIError
    nil
  end
end
