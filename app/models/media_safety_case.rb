# Restricted operational record, not a held photo. No association to a
# creator or post that can cascade on deletion. No media in jobs or mail.
# == Schema Information
#
# Table name: media_safety_cases
#
#  id                 :bigint           not null, primary key
#  alerted_at         :datetime
#  preserved_at       :datetime
#  provider_reference :string           not null
#  signal             :string           not null
#  source_removed_at  :datetime
#  upload_key         :string           not null
#  uploaded_at        :datetime
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  media_asset_id     :bigint           not null
#  user_id            :bigint           not null
#
# Indexes
#
#  index_media_safety_cases_on_media_asset_id  (media_asset_id) UNIQUE
#
class MediaSafetyCase < ApplicationRecord
  validates :signal, inclusion: { in: %w[match classifier manual] }
  validates :upload_key, format: { with: %r{\Amedia/uploads/[a-z0-9]+\z} }

  scope :incomplete, -> { where("alerted_at IS NULL OR preserved_at IS NULL OR source_removed_at IS NULL") }
  scope :overdue, -> { incomplete.where("created_at < ?", 2.minutes.ago) }

  def self.open!(asset, signal)
    transaction do
      incident = create!(media_asset_id: asset.id, user_id: asset.user_id, upload_key: asset.upload_key,
        uploaded_at: asset.uploaded_at, signal: signal.kind.to_s, provider_reference: signal.reference)
      # Even if the creator deleted the draft mid-check, retain the incident.
      MediaAsset.where(id: asset.id).update_all(status: "failed", processed_at: Time.current,
        error: "This photo can't be posted on thin.ly.", updated_at: Time.current)
      incident
    end
  end

  # Retry alerting and preservation independently. A mail outage must not
  # delay preservation; a vault outage must not stop the on-call alert.
  def respond!(storage: MediaStorage.backend, source: nil)
    begin
      unless alerted_at
        ReportMailer.with(case_id: id).media_alert.deliver_now
        update!(alerted_at: Time.current)
      end
    ensure
      preserve!(storage, source) unless preserved_at
      unless source_removed_at
        storage.delete(upload_key)
        update!(source_removed_at: Time.current)
      end
    end
  end

  private

  def preserve!(storage, source)
    if source
      ChildSafety::Vault.new.preserve!(self, source)
    else
      Dir.mktmpdir("preserve") do |dir|
        path = File.join(dir, "source")
        storage.download(upload_key, to: path)
        ChildSafety::Vault.new.preserve!(self, path)
      end
    end
    update!(preserved_at: Time.current)
  end
end
