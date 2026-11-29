require "rails_helper"

# A support paid as a guest counts as an account's only once the account has
# shown the email is theirs. Before, anyone could sign up with a guest
# supporter's address and pass as that creator's supporter.
# rubocop:disable Metrics/BlockLength
RSpec.describe "Email verification and guest supports" do
  let(:creator) { create(:user) }
  let(:page) do
    enable_support_payments
    make_creator_ready(creator, handle: "maria")
  end
  let(:guest_email) { "guest.fan@example.com" }
  let!(:guest_support) do
    create_paid_support(page).tap { |support| support.update_columns(supporter_email: guest_email, supporter_user_id: nil) }
  end

  def signup(email: guest_email)
    create(:user, email: email)
  end

  describe "Support.by_supporter" do
    it "ignores a guest support for an account that hasn't shown the email is theirs" do
      someone = signup
      expect(someone).not_to be_email_verified
      expect(Support.paid.by_supporter(someone)).to be_empty
    end

    it "counts it once they have" do
      fan = signup.verify_email!
      expect(Support.paid.by_supporter(fan)).to contain_exactly(guest_support)
    end

    it "always counts what they paid for while signed in" do
      someone = signup
      guest_support.update_columns(supporter_user_id: someone.id)
      expect(Support.paid.by_supporter(someone)).to contain_exactly(guest_support)
    end
  end

  describe "where supporters are recognised" do
    let(:post_record) do
      page # Stripe ready, Support on
      publish_post(make_poster(creator, handle: "maria"), comments_mode: "supporters")
    end

    it "lets only a verified owner of the address count as a supporter for comments" do
      someone = signup
      expect(PostEngagement.new(post_record, someone).send(:supporter?)).to be(false)

      expect(PostEngagement.new(post_record, someone.verify_email!).send(:supporter?)).to be(true)
    end

    it "does the same for the following feed and Saved" do
      someone = signup
      expect(EngagementBatch.new([ post_record ], someone).engagement_for(post_record).send(:supporter?)).to be(false)
      expect(EngagementBatch.new([ post_record ], someone.verify_email!).engagement_for(post_record).send(:supporter?)).to be(true)
    end
  end

  describe "User#verify_email!" do
    it "marks only the address that was proved" do
      someone = signup
      expect(someone.verify_email!("other@example.com")).not_to be_email_verified
      expect(someone.verify_email!(guest_email.upcase)).to be_email_verified
    end

    it "forgets it when the email changes" do
      someone = signup.verify_email!
      someone.update!(email: "new.address@example.com")
      expect(someone.reload).not_to be_email_verified
    end
  end

  describe "proof of the address" do
    it "comes with a used sign-in link" do
      link, = SignInLink.issue(email: guest_email, terms_accepted: true)
      expect(FanAccounts.for_link!(link)).to be_email_verified
    end

    it "comes with a Google sign-in, which only links verified addresses" do
      allow(Stripe::Customer).to receive(:create).and_return(double(id: "cus_google"))
      payload = { "email_verified" => true, "sub" => "google-1", "email" => guest_email }
      expect(User.from_google(payload, terms_accepted: true)).to be_email_verified
    end
  end

  # Two sign-in links for the same new address used at once: the other signup
  # commits between this one's lookup and its own validation, which then
  # reports the email as taken.
  describe "FanAccounts, when another signup takes the address first" do
    it "opens the account the other signup made, rather than failing the used link" do
      link, = SignInLink.issue(email: guest_email, terms_accepted: true)
      winner = signup
      first_lookup = true
      allow(User).to receive(:find_by).and_wrap_original do |original, *args, **kwargs|
        if first_lookup && kwargs[:email] == guest_email
          first_lookup = false
          nil
        else
          original.call(*args, **kwargs)
        end
      end

      expect(FanAccounts.for_link!(link)).to eq(winner)
    end

    it "still fails on a genuinely invalid account" do
      link, = SignInLink.issue(email: guest_email, terms_accepted: true)
      link.update_columns(terms_accepted: false)
      expect { FanAccounts.create_fan!(link) }.to raise_error(ActiveRecord::RecordInvalid)
    end
  end
end
# rubocop:enable Metrics/BlockLength
