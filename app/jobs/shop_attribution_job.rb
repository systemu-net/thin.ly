# ClickJob can still be waiting in the queue when Stripe confirms payment, and a
# conversion write that failed during settlement is retried here.
class ShopAttributionJob
  include Sidekiq::Job

  def perform(order_id, attempt = 1)
    order = ShopOrder.find_by(id: order_id)
    return unless order&.attribution_pending?

    order.reconcile_source!
    self.class.perform_in(20 * attempt, order_id, attempt + 1) if order.attribution_pending? && attempt < 4
  end
end
