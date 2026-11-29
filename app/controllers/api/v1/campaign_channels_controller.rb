module Api
  module V1
    # The channels inside a guided campaign: budgets, status, launch-kit
    # progress, copy, and extra tracked links for split tests.
    class CampaignChannelsController < ApplicationController
      before_action :authenticate_user!
      skip_before_action :verify_authenticity_token
      before_action :set_campaign
      before_action :set_channel, only: %i[update destroy links]

      # POST /api/v1/campaigns/:campaign_id/channels
      # Add a channel after launch: one from the catalog (`key`), or your own
      # placement (`name`, e.g. "Conference booth").
      def create
        return unless link_quota_available!

        attrs = new_channel_attributes
        return if performed?

        channel = nil
        CampaignChannel.transaction do
          channel = @campaign.channels.create!(attrs)
          create_tracked_link(channel, variant: "A")
        end
        render json: { channel: channel_json(channel), report: CampaignReport.call(@campaign.reload) }, status: :created
      rescue ActiveRecord::RecordInvalid => e
        render json: { errors: e.record.errors.full_messages }, status: :unprocessable_content
      end

      # PATCH /api/v1/campaigns/:campaign_id/channels/:id
      def update
        attrs = update_attributes
        return if performed?

        if @channel.update(attrs)
          render json: { channel: channel_json(@channel), report: CampaignReport.call(@campaign.reload) }
        else
          render json: { errors: @channel.errors.full_messages }, status: :unprocessable_content
        end
      end

      # DELETE /api/v1/campaigns/:campaign_id/channels/:id
      # The channel's links stay in the campaign (and keep redirecting); they
      # are simply no longer attributed to a channel.
      def destroy
        @channel.destroy!
        render json: { report: CampaignReport.call(@campaign.reload) }
      end

      # POST /api/v1/campaigns/:campaign_id/channels/:id/links
      # A second tracked link in the same channel — another ad, another
      # creator, another poster — so the two can be compared.
      def links
        return unless link_quota_available!

        variant = params[:variant].to_s.squish.first(40).presence || next_variant
        destination = params[:destination_url].presence
        link = create_tracked_link(@channel, variant: variant, destination: destination)
        render json: { link: { id: link.id, lookup_code: link.lookup_code, short_url: link.shortened_url, variant: link.variant },
                       report: CampaignReport.call(@campaign.reload) }, status: :created
      rescue ActiveRecord::RecordInvalid => e
        render json: { errors: e.record.errors.full_messages }, status: :unprocessable_content
      end

      private

      def set_campaign
        @campaign = current_user.link_campaigns.find(params[:campaign_id])
      rescue ActiveRecord::RecordNotFound
        render json: { error: "Campaign not found" }, status: :not_found
      end

      def set_channel
        @channel = @campaign.channels.find(params[:id])
      rescue ActiveRecord::RecordNotFound
        render json: { error: "Channel not found" }, status: :not_found
      end

      def link_quota_available!
        quota = current_user.plan
        return true unless quota.links_limit_exceeded?

        render json: {
          error: "You've used all #{quota.links} links included in the #{quota.name} plan this month. Upgrade to add more.",
          upgrade: true
        }, status: :too_many_requests
        false
      end

      def new_channel_attributes
        key = params[:key].to_s
        budget = cents(params[:budget_cents], params[:budget])
        return render_budget_error if over_budget?(budget)

        position = (@campaign.channels.maximum(:position) || -1) + 1
        if (meta = CampaignCatalog.channel(key))
          {
            key: key, name: meta[:name], kind: meta[:kind], budget_cents: budget, position: position,
            utm_source: meta[:utm_source], utm_medium: meta[:utm_medium], launch_url: meta[:launch_url],
            targeting: CampaignCatalog.targeting_for(key, @campaign.audience),
            benchmark: benchmark_for(meta), status: "planned"
          }
        else
          name = params[:name].to_s.squish.first(80)
          return render(json: { error: "Give the channel a name." }, status: :unprocessable_content) if name.blank?

          slug = name.parameterize(separator: "_").first(28).presence || "channel"
          kind = params[:kind].to_s.presence_in(CampaignChannel::KINDS) || (budget.positive? ? "paid" : "owned")
          {
            key: unique_key("custom_#{slug}"), name: name, kind: kind, budget_cents: budget, position: position,
            utm_source: slug, utm_medium: kind == "paid" ? "paid" : "referral", status: "planned"
          }
        end
      end

      def update_attributes
        attrs = {}
        attrs[:name] = params[:name].to_s.squish.first(80) if params[:name].present? && @channel.key.start_with?("custom_")
        attrs[:status] = params[:status] if params[:status].present?

        if params.key?(:budget_cents) || params.key?(:budget)
          budget = cents(params[:budget_cents], params[:budget])
          return render_budget_error if over_budget?(budget, except: @channel)

          attrs[:budget_cents] = budget
        end

        attrs[:checklist] = checklist_with_progress if params.key?(:checklist_done)
        attrs[:creative] = edited_creative if params[:creative].present?
        attrs[:targeting] = clean_list(params[:targeting], 8, 160) if params.key?(:targeting)
        attrs
      end

      # `checklist_done` is the list of step keys that are ticked.
      def checklist_with_progress
        done = Array(params[:checklist_done]).map(&:to_s)
        Array(@channel.checklist).map { |step| step.merge("done" => done.include?(step["key"])) }
      end

      def edited_creative
        incoming = params[:creative].respond_to?(:to_unsafe_h) ? params[:creative].to_unsafe_h : {}
        creative = (@channel.creative || {}).dup
        creative["headlines"] = clean_list(incoming["headlines"], 6, 300) if incoming.key?("headlines")
        creative["bodies"] = clean_list(incoming["bodies"], 6, 600) if incoming.key?("bodies")
        creative["cta"] = incoming["cta"].to_s.squish.first(30) if incoming["cta"].present?
        creative["source"] = "edited"
        creative
      end

      def clean_list(values, max_items, max_length)
        Array(values).map { |v| v.to_s.gsub(/[[:cntrl:]]/, " ").squish.first(max_length) }.compact_blank.uniq.first(max_items)
      end

      def cents(cents_param, major_param)
        return [ cents_param.to_i, 0 ].max if cents_param.present?

        amount = major_param.to_s.gsub(/[^\d.]/, "")
        amount.present? ? (amount.to_f * 100).round : 0
      end

      def over_budget?(budget, except: nil)
        others = @campaign.channels.where.not(id: except&.id).sum(:budget_cents)
        others + budget > @campaign.budget_cents
      end

      def render_budget_error
        render json: {
          error: "That takes the channels over the campaign budget. Raise the campaign budget first, or lower another channel."
        }, status: :unprocessable_content
      end

      def unique_key(base)
        key = base
        suffix = 2
        while @campaign.channels.exists?(key: key)
          key = "#{base.first(36)}_#{suffix}"
          suffix += 1
        end
        key
      end

      def benchmark_for(meta)
        out = {}
        out.merge!("cpc_low_cents" => meta[:cpc][0], "cpc_high_cents" => meta[:cpc][1]) if meta[:cpc]
        out.merge!("cpm_low_cents" => meta[:cpm][0], "cpm_high_cents" => meta[:cpm][1]) if meta[:cpm]
        out
      end

      def next_variant
        used = @channel.links.pluck(:variant).compact
        ("A".."Z").find { |letter| used.exclude?(letter) } || "V#{used.size + 1}"
      end

      def create_tracked_link(channel, variant:, destination: nil)
        base = destination.presence || @campaign.destination_url
        raise ActiveRecord::RecordInvalid.new(@campaign.tap { |c| c.errors.add(:destination_url, "is missing — set a destination on the campaign first") }) if base.blank?

        url = TrackedUrl.with_utm(
          base,
          source: channel.utm_source, medium: channel.utm_medium,
          campaign: @campaign.plan.dig("channels", 0, "utm", "campaign").presence || @campaign.name.parameterize,
          content: variant == "A" ? nil : variant.parameterize
        )
        link = Link.create!(
          user: current_user, original_url: url,
          title: "#{@campaign.name} · #{channel.name}#{variant == 'A' ? '' : " · #{variant}"}".truncate(140),
          link_campaign: @campaign, campaign_channel: channel, governance_enabled: true, variant: variant
        )
        current_user.plan.api_requests.create!(logable: link)
        begin
          LinkScannerJob.perform_async(link.id)
          QrCodeGeneratorJob.perform_async(link.id)
        rescue StandardError => e
          Rails.logger.error("[CampaignChannels] could not enqueue link jobs: #{e.class}: #{e.message}")
        end
        link
      end

      def channel_json(channel)
        channel.as_json(only: %i[id key name kind status budget_cents position utm_source utm_medium launched_at])
      end
    end
  end
end
