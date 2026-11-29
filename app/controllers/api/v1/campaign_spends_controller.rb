module Api
  module V1
    # The money ledger for a campaign: what the customer actually paid each
    # channel. thin.ly records these figures; it never moves money.
    class CampaignSpendsController < ApplicationController
      before_action :authenticate_user!
      skip_before_action :verify_authenticity_token
      before_action :set_campaign

      # GET /api/v1/campaigns/:campaign_id/spends
      def index
        names = @campaign.channels.to_h { |c| [ c.id, c.name ] }
        render json: {
          spends: @campaign.spends.order(spent_on: :desc, id: :desc).limit(500).map { |s| spend_json(s, names) }
        }
      end

      # POST /api/v1/campaigns/:campaign_id/spends
      #   { channel_id: 12, amount: "84.50", spent_on: "2026-11-26", note: "Day 3" }
      # `mode: "total"` treats the amount as the channel's running total to
      # date (what an ad dashboard shows) and records only the difference.
      def create
        channel = @campaign.channels.find_by(id: params[:channel_id]) ||
                  @campaign.channels.find_by(key: params[:channel].to_s)
        return render json: { error: "Pick the channel this spend belongs to." }, status: :unprocessable_content unless channel

        amount = amount_cents
        if params[:mode].to_s == "total"
          already = channel.spends.sum(:amount_cents)
          amount -= already
          if amount <= 0
            return render json: {
              error: "#{channel.name} already has #{already / 100.0} logged, which is at least that total. Delete an entry to lower it."
            }, status: :unprocessable_content
          end
        end

        spend = channel.spends.build(
          link_campaign: @campaign, amount_cents: amount,
          spent_on: parse_date(params[:spent_on]) || Date.current,
          note: params[:note].to_s.squish.first(200).presence,
          source: current_api_key ? "api" : "manual"
        )

        if spend.save
          render json: { spend: spend_json(spend, channel.id => channel.name), report: CampaignReport.call(@campaign) }, status: :created
        else
          render json: { errors: spend.errors.full_messages }, status: :unprocessable_content
        end
      end

      # DELETE /api/v1/campaigns/:campaign_id/spends/:id
      def destroy
        spend = @campaign.spends.find_by(id: params[:id])
        return render json: { error: "Entry not found" }, status: :not_found unless spend

        spend.destroy!
        render json: { report: CampaignReport.call(@campaign) }
      end

      private

      def set_campaign
        @campaign = current_user.link_campaigns.find(params[:campaign_id])
      rescue ActiveRecord::RecordNotFound
        render json: { error: "Campaign not found" }, status: :not_found
      end

      def amount_cents
        return params[:amount_cents].to_i if params[:amount_cents].present?

        (params[:amount].to_s.gsub(/[^\d.]/, "").to_f * 100).round
      end

      def parse_date(value)
        Date.parse(value.to_s) if value.present?
      rescue ArgumentError, TypeError
        nil
      end

      def spend_json(spend, names)
        { id: spend.id, channel_id: spend.campaign_channel_id, channel_name: names[spend.campaign_channel_id],
          amount_cents: spend.amount_cents, spent_on: spend.spent_on.iso8601, note: spend.note, source: spend.source }
      end
    end
  end
end
