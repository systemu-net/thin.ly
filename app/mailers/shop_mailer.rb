class ShopMailer < ApplicationMailer
  def sale
    order = ShopOrder.find(params[:order_id])
    send_notice(order, order.profile.user, "New #{order.commission? ? 'commission' : 'sale'}", "/@#{order.profile.handle}#shop")
  end

  def receipt
    order = ShopOrder.find(params[:order_id])
    return guest_receipt(order) if order.guest_key?

    send_notice(order, order.buyer, order.commission? ? "Commission received" : "Your download is ready", "/following?tab=purchases")
  end

  def delivery
    order = ShopOrder.find(params[:order_id])
    send_notice(order, order.buyer, "Your commission is ready", "/following?tab=purchases")
  end

  private

  def guest_receipt(order)
    return unless order.guest_email.present? && order.paid_at && order.downloadable?

    @order = order
    @amount = SupportPayments.money(order.amount_cents, order.currency)
    token = order.signed_id(purpose: ShopOrder::GUEST_LINK_PURPOSE, expires_in: ShopOrder::GUEST_LINK_LIFETIME)
    base = "#{SalesMessages.app_origin.chomp('/')}/shop/download"
    @url = "#{base}#token=#{CGI.escape(token)}"
    @recovery_url = "#{base}?order=#{order.id}"
    headers["X-Mailgun-Track"] = "no"
    mail to: order.guest_email, subject: "Your download is ready | thin.ly", template_name: "guest_receipt"
  end

  def send_notice(order, recipient, title, path)
    return unless recipient && order.paid_at && order.status != "refunded"

    amount = SupportPayments.money(order.amount_cents, order.currency)
    mail to: recipient.email, subject: "#{title} | thin.ly",
         body: "#{title}\n\nOrder ##{order.id} from @#{order.profile.handle} · #{amount} #{order.currency}\n\nView your order: #{SalesMessages.app_origin}#{path}"
  end
end
