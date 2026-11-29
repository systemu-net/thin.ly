# The two emails about a customer's own domain: "it's live" (DNS can take an
# hour, so they have usually left the page by then) and "it stopped working"
# (their shared links on it are failing until they fix DNS). Each is sent once
# per change — CustomDomains::Check records when.
class CustomDomainMailer < ApplicationMailer
  def live
    load_domain
    mail to: @user.email, subject: "#{@domain.hostname} is live — your links carry your name now"
  end

  def broken
    load_domain
    @problem = @domain.last_check["problem"]
    mail to: @user.email, subject: "#{@domain.hostname} stopped pointing to thin.ly"
  end

  private

  def load_domain
    @domain = CustomDomain.find(params[:domain_id])
    @user = @domain.user
    @name = @user.profile&.display_name.presence || "there"
    @origin = SalesMessages.app_origin
    @example = @user.links.where(custom_domain_id: @domain.id).order(created_at: :desc).first
  end
end
