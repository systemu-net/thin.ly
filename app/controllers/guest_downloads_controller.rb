# No session privileges, third-party scripts or analytics on a download link.
class GuestDownloadsController < ActionController::Base
  layout false
  skip_forgery_protection
  before_action :private_response

  def show
    @order_number = order_number
  end

  def create
    return limited unless RequestThrottle.allow?("guest:file:#{request.remote_ip}", limit: 30, period: 60)

    token = params[:token]
    if token.is_a?(String) && token.bytesize.between?(1, 1024)
      order = ShopOrder.redeemable.find_signed(token, purpose: ShopOrder::GUEST_LINK_PURPOSE)
    end
    return render(:show, status: :not_found, locals: { state: :invalid }) unless order&.downloadable?
    return unavailable unless MediaStorage.configured?

    send_data ShopFile.read(order.file_key), filename: order.filename, type: "application/octet-stream", disposition: "attachment"
  rescue Errno::ENOENT, Aws::Errors::ServiceError
    unavailable
  end

  def resend
    return limited unless RequestThrottle.allow?("guest:resend:#{request.remote_ip}", limit: 10, period: 15.minutes.to_i)

    number = order_number
    order = ShopOrder.redeemable.find_by(id: number) if number
    if order && order.guest_email.casecmp?(params[:email].to_s.strip) &&
       RequestThrottle.allow?("guest:receipt:#{order.id}", limit: 3, period: 1.hour.to_i)
      ShopMailer.with(order_id: order.id).receipt.deliver_later
    end
    render :show, locals: { state: :sent }
  end

  private

  def private_response
    no_store
    response.set_header("Referrer-Policy", "no-referrer")
    response.set_header("X-Robots-Tag", "noindex, nofollow")
    @nonce = SecureRandom.base64(18)
    response.set_header("Content-Security-Policy",
                        "default-src 'none'; style-src 'nonce-#{@nonce}'; script-src 'nonce-#{@nonce}'; " \
                        "form-action 'self'; base-uri 'none'; frame-ancestors 'none'")
  end

  def order_number
    params[:order].to_s.strip.delete_prefix("#")[/\A[1-9]\d{0,17}\z/]
  end

  def limited
    render :show, status: :too_many_requests, locals: { state: :limited }
  end

  def unavailable
    render :show, status: :service_unavailable, locals: { state: :unavailable }
  end
end
