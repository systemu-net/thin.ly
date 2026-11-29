# frozen_string_literal: true

class Users::RegistrationsController < Devise::RegistrationsController
  include RackSessionFix
  respond_to :json

  before_action :authorize_admin, only: [ :update, :destroy ]

  skip_before_action :verify_authenticity_token
  before_action :configure_sign_up_params, only: [ :create ]
  before_action :configure_account_update_params, only: [ :update ]

  # GET /resource/sign_up
  # def new
  #   super
  # end

  # POST /resource
  # Records where the new customer came from (a rep's or a friend's ?ref=, UTM
  # tags) so the sales cockpit can credit the right person.
  def create
    super do |user|
      next unless user.persisted?

      SignupAttribution.stamp!(user, params[:attribution])
      FirstWeek.welcome!(user)
    end
  end

  # GET /resource/edit
  # def edit
  #   super
  # end

  # PUT /resource
  # def update
  #   super
  # end

  # DELETE /resource
  # def destroy
  #   super
  # end

  # GET /resource/cancel
  # Forces the session data which is usually expired after sign
  # in to be expired now. This is useful if the user wants to
  # cancel oauth signing in/up in the middle of the process,
  # removing all OAuth session data.
  # def cancel
  #   super
  # end

  # protected

  # If you have extra params to permit, append them to the sanitizer.
  # def configure_sign_up_params
  #   devise_parameter_sanitizer.permit(:sign_up, keys: [:attribute])
  # end

  # Permit extra sign-up params (terms_accepted)
  protected
  def configure_sign_up_params
    devise_parameter_sanitizer.permit(:sign_up, keys: [ :terms_accepted, :avatar, :avatar_cache ])
  end

  # The @name claimed on the homepage comes along as user[handle]. The profile
  # made at sign-up gets it if it's still free; if not, sign-up goes ahead
  # with the usual handle (User#create_default_profile).
  def build_resource(hash = {})
    super
    claimed = params[:user][:handle] if params[:user].is_a?(ActionController::Parameters)
    resource.signup_handle = claimed if claimed.is_a?(String)
  end

  # If you have extra params to permit, append them to the sanitizer.
  def configure_account_update_params
    devise_parameter_sanitizer.permit(:account_update, keys: [ :avatar, :avatar_cache, :remove_avatar ])
  end

  # The path used after sign up.
  # def after_sign_up_path_for(resource)
  #   super(resource)
  # end

  # The path used after sign up for inactive accounts.
  # def after_inactive_sign_up_path_for(resource)
  #   super(resource)
  # end
  private

  def respond_with(resource, _opts = {})
    if request.method == "POST" && resource.persisted?
      render :create, status: :created
    elsif request.method == "DELETE"
      render json: { status: { code: 200, message: "Account deleted successfully." } }, status: :ok
    else
      render json: {
        message: "User couldn't be created successfully. #{resource.errors.full_messages.to_sentence}"
      }, status: :unprocessable_content
    end
  end

  private

  def authorize_admin
    unless current_user.email == ENV["ADMIN_EMAIL"] || Rails.application.credentials.fetch(:admin_email)
      render json: { message: "You are not authorized to perform this action." }, status: :unauthorized
    end
  end
end
