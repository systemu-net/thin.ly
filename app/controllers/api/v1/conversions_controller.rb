module Api
  module V1
    # Conversions: the signup, lead or sale that followed a click.
    #
    #   POST /api/v1/conversions/track   public  — called by t.js in a visitor's browser
    #   POST /api/v1/conversions         API key — server-to-server postback
    #   GET  /api/v1/conversions         signed in / API key — recent conversions
    class ConversionsController < ApplicationController
      before_action :authenticate_user!, only: %i[index create]
      skip_before_action :verify_authenticity_token

      UID_FORMAT = /\A[A-Za-z0-9_-]{8,40}\z/

      # Browser beacon. Deliberately uninformative: it answers 202 whether or
      # not the click id exists, so it cannot be used to probe for valid ids.
      def track
        payload = beacon_payload
        uid = payload["cid"].to_s

        if uid.match?(UID_FORMAT) && RequestThrottle.allow?("conv:#{request.remote_ip}", limit: 120, period: 60)
          attributes = {
            event_name: payload["event"].presence || "conversion",
            value_cents: major_to_cents(payload["value"]),
            currency: payload["currency"],
            external_id: payload["id"],
            source: "pixel"
          }
          click = Click.find_by(uid: uid)
          if click
            Conversion.record_for_click!(click, **attributes)
          else
            enqueue_retry(uid, attributes)
          end
        end

        head :accepted
      rescue StandardError => e
        Rails.logger.warn("[Conversions] beacon failed: #{e.class}: #{e.message}")
        head :accepted
      end

      def track_preflight
        head :no_content
      end

      # Server-to-server. The click must belong to one of the caller's links.
      def create
        click = Click.joins(:link).where(links: { user_id: current_user.id }).find_by(uid: params[:click_id].to_s)
        return render json: { error: "No click with that id on your links. Pass the tly_cid value your page received." }, status: :not_found unless click

        conversion, created = Conversion.record_for_click!(
          click,
          event_name: params[:event].presence || "conversion",
          value_cents: params[:value_cents].present? ? params[:value_cents].to_i : major_to_cents(params[:value]),
          currency: params[:currency],
          external_id: params[:external_id],
          source: "api",
          occurred_at: parse_time(params[:occurred_at])
        )
        return render json: { error: "This click has reached its conversion limit." }, status: :too_many_requests unless conversion

        render json: { conversion: conversion_json(conversion), created: created }, status: created ? :created : :ok
      rescue ActiveRecord::RecordInvalid => e
        render json: { errors: e.record.errors.full_messages }, status: :unprocessable_content
      end

      def index
        scope = Conversion.joins(:link).where(links: { user_id: current_user.id })
        scope = scope.where(link_campaign_id: params[:campaign_id]) if params[:campaign_id].present?
        render json: { conversions: scope.order(occurred_at: :desc).limit(100).map { |c| conversion_json(c) } }
      end

      private

      # t.js posts JSON as text/plain so the browser sends it without a CORS
      # preflight; accept that, real JSON, and form posts alike.
      def beacon_payload
        raw = request.raw_post.to_s
        parsed = raw.start_with?("{") ? JSON.parse(raw.byteslice(0, 4096)) : nil
        return parsed.slice("cid", "event", "value", "currency", "id") if parsed.is_a?(Hash)

        params.permit(:cid, :event, :value, :currency, :id).to_h
      rescue JSON::ParserError
        {}
      end

      def enqueue_retry(uid, attributes)
        ConversionJob.perform_in(ConversionJob::RETRY_IN, uid, attributes.stringify_keys.compact, 2)
      rescue StandardError => e
        Rails.logger.warn("[Conversions] could not queue retry: #{e.class}: #{e.message}")
      end

      def major_to_cents(value)
        return 0 if value.blank?

        [ (value.to_s.gsub(/[^\d.]/, "").to_f * 100).round, 0 ].max
      end

      def parse_time(value)
        Time.zone.parse(value.to_s) if value.present?
      rescue ArgumentError
        nil
      end

      def conversion_json(conversion)
        {
          id: conversion.id, event: conversion.event_name, value_cents: conversion.value_cents,
          currency: conversion.currency, external_id: conversion.external_id, source: conversion.source,
          campaign_id: conversion.link_campaign_id, channel_id: conversion.campaign_channel_id,
          link_id: conversion.link_id, occurred_at: conversion.occurred_at
        }
      end
    end
  end
end
