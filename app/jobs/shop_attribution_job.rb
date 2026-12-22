# ClickJob can still be waiting in the queue when Stripe confirms payment.
class ShopAttributionJob
  include Sidekiq::Job

  def perform(order_id, attempt = 1)
    order = ShopOrder.find_by(id: order_id)
    return unless order&.click_uid && order.status != "refunded"

    order.reconcile_source!
    self.class.perform_in(20 * attempt, order_id, attempt + 1) if order.click_uid && attempt < 4
  end
end
