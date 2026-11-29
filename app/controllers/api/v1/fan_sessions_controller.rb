module Api
  module V1
    # Sign in, or sign up, with an emailed code: no password. A visitor on a
    # creator's page types their email, gets a 6-digit code, types it on the
    # same page and carries on (CREATOR_PAGES.md, phase 1). The email also
    # has a link, for when it's opened on another device.
    #
    #   POST /api/v1/fans/sign_in_link  { email, name?, return_to?, attribution?, terms_accepted }
    #   POST /api/v1/fans/sign_in       { email, code }  or  { token }
    class FanSessionsController < ApplicationController
      skip_before_action :verify_authenticity_token

      def create_link
        unless RequestThrottle.allow?("fans:link:#{request.remote_ip}", limit: 10, period: 15.minutes.to_i)
          return render json: { error: "Too many tries. Give it a few minutes." }, status: :too_many_requests
        end

        email = SignInLink.normalize_email(params[:email])
        unless email.length <= 254 && email.match?(URI::MailTo::EMAIL_REGEXP)
          return render json: { error: "That doesn't look like an email address." }, status: :unprocessable_content
        end
        unless ActiveModel::Type::Boolean.new.cast(params[:terms_accepted])
          return render json: { error: "Please agree to the Terms to continue." }, status: :unprocessable_content
        end

        issued = SignInLink.issue(
          email: email, ip: request.remote_ip, name: params[:name],
          return_to: params[:return_to], attribution: attribution, terms_accepted: true
        )
        if issued
          link, token, code = issued
          FanMailer.with(link_id: link.id, token: token, code: code).sign_in.deliver_later
        end
        # The same answer whether the address has an account, is new, or has
        # had its emails for now: nobody learns who uses thin.ly from here.
        render json: { sent: true, email: email }, status: :accepted
      end

      def create
        unless RequestThrottle.allow?("fans:sign_in:#{request.remote_ip}", limit: 20, period: 15.minutes.to_i)
          return render json: { error: "Too many tries. Give it a few minutes." }, status: :too_many_requests
        end

        link = if params[:token].present?
          SignInLink.redeem_token(params[:token])
        else
          SignInLink.redeem_code(params[:email], params[:code])
        end
        unless link
          message = params[:token].present? ? "This link has expired or was already used. Ask for a new code." : "That code didn't work. Check it, or ask for a new one."
          return render json: { error: message }, status: :unauthorized
        end

        user = FanAccounts.for_link!(link)
        FanAccounts.issue_token!(self, user)
        render json: { user: FanAccounts.user_json(user), return_to: link.return_to }, status: :ok
      rescue ActiveRecord::RecordInvalid => e
        render json: { error: e.record.errors.full_messages.to_sentence }, status: :unprocessable_content
      end

      private

      # Where they came from ("?ref=maria"), kept until the account exists.
      def attribution
        raw = params[:attribution]
        return nil unless raw.respond_to?(:to_unsafe_h)

        hash = raw.to_unsafe_h
        hash.to_json.bytesize <= 2_000 ? hash : nil
      end
    end
  end
end
