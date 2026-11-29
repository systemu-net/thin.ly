# == Schema Information
#
# Table name: membership_payments
#
#  id                       :bigint           not null, primary key
#  amount_cents             :integer          default(0), not null
#  currency                 :string
#  fee_cents                :integer          default(0), not null
#  paid_at                  :datetime
#  refunded_cents           :integer          default(0), not null
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  membership_id            :bigint
#  stripe_invoice_id        :string           not null
#  stripe_payment_intent_id :string
#
# Indexes
#
#  index_membership_payments_on_membership_id             (membership_id)
#  index_membership_payments_on_stripe_invoice_id         (stripe_invoice_id) UNIQUE
#  index_membership_payments_on_stripe_payment_intent_id  (stripe_payment_intent_id)
#
# Foreign Keys
#
#  fk_rails_...  (membership_id => memberships.id) ON DELETE => cascade
#
class MembershipPayment < ApplicationRecord
  belongs_to :membership, optional: true
end
