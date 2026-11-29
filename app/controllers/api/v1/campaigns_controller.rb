module Api
  module V1
    class CampaignsController < ApplicationController
      include CampaignBrief

      # New link groups per person. Far above what anyone makes by hand.
      GROUPS_PER_MINUTE = 20
      GROUPS_PER_DAY = 500

      before_action :authenticate_user!
      skip_before_action :verify_authenticity_token
      before_action :set_campaign, only: %i[show update destroy pause resume report debrief pixels]

      # GET /api/v1/campaigns
      def index
        @campaigns = current_user.link_campaigns
          .includes(:links)
          .order(created_at: :desc)
          .to_a
        cards = CampaignReport.cards(@campaigns.select(&:guided?))

        render json: {
          campaigns: @campaigns.map { |c| serialize_campaign(c, include_links: true, card: cards[c.id]) }
        }
      end

      # GET /api/v1/campaigns/:id
      def show
        card = @campaign.guided? ? CampaignReport.cards([ @campaign ])[@campaign.id] : nil
        render json: serialize_campaign(@campaign, include_links: true, card: card)
      end

      # POST /api/v1/campaigns: a link group. It can't set a goal, so it never
      # makes a guided campaign (CampaignLauncher does), and groups don't count
      # toward the plan's campaigns. The throttle only stops a script.
      def create
        unless group_creation_allowed?
          return render json: { error: "That's a lot of new groups at once. Try again in a little while." },
                        status: :too_many_requests
        end

        @campaign = current_user.link_campaigns.build(campaign_params)

        if @campaign.save
          render json: serialize_campaign(@campaign), status: :created
        else
          render json: { errors: @campaign.errors.full_messages }, status: :unprocessable_entity
        end
      end

      # PATCH /api/v1/campaigns/:id
      def update
        if @campaign.update(campaign_params)
          render json: serialize_campaign(@campaign)
        else
          render json: { errors: @campaign.errors.full_messages }, status: :unprocessable_content
        end
      end

      # DELETE /api/v1/campaigns/:id
      def destroy
        if @campaign.default?
          return render json: { error: "The default campaign cannot be deleted." }, status: :unprocessable_entity
        end

        @campaign.destroy!
        head :no_content
      end

      # POST /api/v1/campaigns/:id/pause
      def pause
        @campaign.pause_all!(user: current_user, reason: params[:reason])
        render json: { message: "Campaign paused", state: @campaign.state }
      end

      # POST /api/v1/campaigns/:id/resume
      def resume
        @campaign.resume_all!(user: current_user, reason: params[:reason])
        render json: { message: "Campaign resumed", state: @campaign.state }
      end

      # ── Guided campaigns ────────────────────────────────────────────────────

      # POST /api/v1/campaigns/plan
      # Brief in, plan out. Nothing is saved. Pass `inspect: true` to have
      # thin.ly read the destination page and fill in what the brief left out;
      # pass back an edited `plan` to re-check a custom budget split.
      def plan
        brief = brief_from_params
        site = inspect_destination(brief) if truthy?(params[:inspect])
        brief[:site] = site if site&.dig("ok")

        render json: {
          plan: CampaignLauncher.new(user: current_user, brief: brief, client_plan: params[:plan]).preview,
          site: site,
          ai: ai_status
        }
      rescue CampaignLauncher::Error => e
        render json: { error: e.message }, status: e.status
      end

      # POST /api/v1/campaigns/copy
      # Same input as /plan; returns the plan with AI-written copy, targeting
      # and rationale. Counts against the plan's monthly AI allowance.
      def copy
        return render json: { error: "The AI copilot is not configured on this server.", ai: ai_status }, status: :service_unavailable unless CampaignCopilot.configured?

        unless PlanEntitlements.allowed?(current_user, :ai_runs)
          return render json: { error: PlanEntitlements.upgrade_message(current_user, :ai_runs), upgrade: true, ai: ai_status }, status: :too_many_requests
        end

        brief = brief_from_params
        base = CampaignLauncher.new(user: current_user, brief: brief, client_plan: params[:plan]).preview
        enhanced = CampaignCopilot.new(user: current_user).enhance(base, brief: brief, site: brief[:site] || {})

        render json: { plan: enhanced, ai: ai_status }
      rescue CampaignLauncher::Error => e
        render json: { error: e.message }, status: e.status
      rescue CampaignCopilot::Unavailable => e
        render json: { error: e.message, ai: ai_status }, status: :service_unavailable
      end

      # POST /api/v1/campaigns/launch
      # Creates the campaign, its channels and a tracked link for each one.
      def launch
        campaign = CampaignLauncher.call(user: current_user, brief: brief_from_params, client_plan: params[:plan])
        render json: {
          campaign: serialize_campaign(campaign, card: CampaignReport.cards([ campaign ])[campaign.id]),
          report: CampaignReport.call(campaign)
        }, status: :created
      rescue CampaignLauncher::Error => e
        render json: { error: e.message, upgrade: e.status == :too_many_requests }, status: e.status
      end

      # GET /api/v1/campaigns/:id/report
      def report
        render json: CampaignReport.call(@campaign)
      end

      # POST /api/v1/campaigns/:id/debrief
      # An analyst's read of the live numbers, written by the AI copilot.
      def debrief
        return render json: { error: "The AI copilot is not configured on this server.", ai: ai_status }, status: :service_unavailable unless CampaignCopilot.configured?

        unless PlanEntitlements.allowed?(current_user, :ai_runs)
          return render json: { error: PlanEntitlements.upgrade_message(current_user, :ai_runs), upgrade: true, ai: ai_status }, status: :too_many_requests
        end

        result = CampaignCopilot.new(user: current_user).debrief(CampaignReport.call(@campaign), campaign: @campaign)
        render json: { debrief: result, ai: ai_status }
      rescue CampaignCopilot::Unavailable => e
        render json: { error: e.message, ai: ai_status }, status: :service_unavailable
      end

      # PUT /api/v1/campaigns/:id/pixels   { pixel_ids: [1, 2] }
      # Replaces the set of retargeting pixels fired by this campaign's links.
      def pixels
        wanted = current_user.tracking_pixels.where(id: Array(params[:pixel_ids]).map(&:to_i)).pluck(:id)

        LinkCampaign.transaction do
          @campaign.pixel_attachments.where.not(tracking_pixel_id: wanted).destroy_all
          have = @campaign.pixel_attachments.pluck(:tracking_pixel_id)
          (wanted - have).each { |id| @campaign.pixel_attachments.create!(tracking_pixel_id: id) }
        end

        render json: { pixel_ids: @campaign.pixel_attachments.pluck(:tracking_pixel_id).sort }
      end

      private

      def set_campaign
        @campaign = current_user.link_campaigns.includes(:links).find(params[:id])
      rescue ActiveRecord::RecordNotFound
        render json: { error: "Campaign not found" }, status: :not_found
      end

      def group_creation_allowed?
        key = "groups:create:#{current_user.id}"
        RequestThrottle.allow?("#{key}:m", limit: GROUPS_PER_MINUTE, period: 60) &&
          RequestThrottle.allow?("#{key}:d", limit: GROUPS_PER_DAY, period: 1.day.to_i)
      end

      def campaign_params
        # :default is intentionally excluded — the default flag cannot be changed via the API
        permitted = params.require(:campaign).permit(
          :name, :description, :state, :accent_color,
          :budget_cents, :currency, :starts_on, :ends_on, :destination_url,
          :brand_name, :offer, :audience, :audience_notes, :kpi_target, :track_conversions
        )
        permitted[:audience] = nil if permitted.key?(:audience) && permitted[:audience].blank?
        permitted
      end

      def ai_status
        {
          available: CampaignCopilot.configured?,
          limit: PlanEntitlements.limit(current_user, :ai_runs),
          used: PlanEntitlements.used(current_user, :ai_runs),
          remaining: PlanEntitlements.remaining(current_user, :ai_runs)
        }
      end

      def serialize_campaign(campaign, include_links: false, card: nil)
        links_count  = campaign.links.size
        total_clicks = campaign.links.sum(&:clicks_count)

        data = {
          id:           campaign.id,
          name:         campaign.name,
          description:  campaign.description,
          state:        campaign.state,
          accent_color: campaign.accent_color,
          default:      campaign.default,
          links_count:  links_count,
          total_clicks: total_clicks,
          created_at:   campaign.created_at,
          updated_at:   campaign.updated_at,
          guided:       campaign.guided?
        }

        if campaign.guided?
          data.merge!(
            goal:            campaign.goal,
            goal_label:      CampaignCatalog.goal(campaign.goal)&.dig(:label),
            audience:        campaign.audience,
            audience_label:  CampaignCatalog.audience(campaign.audience)&.dig(:label),
            brand_name:      campaign.brand_name,
            destination_url: campaign.destination_url,
            budget_cents:    campaign.budget_cents,
            currency:        campaign.currency,
            starts_on:       campaign.starts_on,
            ends_on:         campaign.ends_on,
            kpi_target:      campaign.kpi_target,
            launched_at:     campaign.launched_at
          )
          data[:card] = card if card
        end

        if include_links
          data[:links] = campaign.links.map { |l|
            {
              id:           l.id,
              lookup_code:  l.lookup_code,
              original_url: l.original_url,
              title:        l.title,
              state:        l.state,
              clicks_count: l.clicks_count
            }
          }
        end

        data
      end
    end
  end
end
