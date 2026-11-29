# The link in a members-only post email that stops them, without signing in
# (MemberEmailsController). Signed and tied to one membership.
module MemberEmails
  module_function

  def token_for(membership)
    verifier.generate(membership.id, purpose: :member_post_emails)
  end

  def membership_for(token)
    id = verifier.verified(token.to_s, purpose: :member_post_emails)
    id && Membership.find_by(id: id)
  end

  def verifier
    @verifier ||= ActiveSupport::MessageVerifier.new(
      Rails.application.key_generator.generate_key("thinly member post emails", 32),
      digest: "SHA256", serializer: JSON, url_safe: true
    )
  end
end
