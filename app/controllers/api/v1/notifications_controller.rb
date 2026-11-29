module Api
  module V1
    # What happened that this person should know about, newest first: the
    # bell (CREATOR_PAGES.md, phase 1: new supporters; phase 4: follows,
    # likes, comments and replies).
    #
    #   GET  /api/v1/notifications?before=<cursor>
    #   GET  /api/v1/notifications/unread           { unread } — the bell's dot, checked every minute
    #   POST /api/v1/notifications/read   { ids?: [] }  (none = all)
    class NotificationsController < ApplicationController
      skip_before_action :verify_authenticity_token
      before_action :authenticate_user!

      PAGE = 30

      # Newest first by created_at, which a grouped like notice moves forward
      # each time it comes back; the cursor follows that order.
      def index
        scope = current_user.notifications.newest_first.includes(actor: :profile)
        after = CursorPaging.decode(params[:before])
        scope = scope.where("(notifications.created_at, notifications.id) < (?, ?)", after[0], after[1]) if after
        rows, cursor = CursorPaging.page(scope.limit(PAGE + 1).to_a, PAGE) { |last| CursorPaging.encode(last.created_at, last.id) }
        render json: {
          notifications: rows.map { |notification| present(notification) },
          unread: current_user.notifications.unread.count,
          more: cursor.present?,
          next_cursor: cursor
        }
      end

      def unread
        render json: { unread: current_user.notifications.unread.count }
      end

      def read
        scope = current_user.notifications.unread
        scope = scope.where(id: Array(params[:ids]).map(&:to_i)) if params[:ids].present?
        scope.update_all(read_at: Time.current, updated_at: Time.current)
        render json: { unread: current_user.notifications.unread.count }
      end

      private

      def present(notification)
        actor = notification.actor
        {
          id: notification.id,
          kind: notification.kind,
          text: text_for(notification),
          href: href_for(notification),
          read: notification.read?,
          created_at: notification.created_at.iso8601,
          # Phase 4: whose photo the bell shows beside it.
          actor: actor && { name: CommentPresenter.name_of(actor), avatar_url: actor.avatar.present? ? actor.avatar.url : nil }
        }
      end

      def text_for(notification)
        data = notification.data.to_h
        case notification.kind
        when "support.received"
          amount = SupportPayments.money(data["amount_cents"].to_i, data["currency"].presence || "USD")
          "#{data['name'].presence || 'Someone'} supported you with #{amount}"
        when "post.not_published"
          "A scheduled post didn't go out and is back in your drafts. #{data['reason']}".strip
        when "member.joined"
          amount = SupportPayments.money(data["amount_cents"].to_i, data["currency"].presence || "USD")
          name = data["name"].presence || "Someone"
          # "Make this monthly" has no tier to join.
          if data["kind"] == "monthly"
            "#{name} now supports you every month (#{amount}/month)"
          else
            "#{name} joined #{data['label']} (#{amount}/#{data['interval'] == 'year' ? 'year' : 'month'})"
          end
        when "follow.new" then "#{data['name'].presence || 'Someone'} followed you"
        when "post.liked"
          others = data["count"].to_i - 1
          name = data["name"].presence || "Someone"
          others.positive? ? "#{name} and #{others} #{others == 1 ? 'other' : 'others'} liked your post" : "#{name} liked your post"
        when "comment.new" then "#{data['name'].presence || 'Someone'} commented: “#{data['excerpt']}”"
        when "comment.reply" then "#{data['name'].presence || 'Someone'} replied to your comment: “#{data['excerpt']}”"
        # Counted as it is now, and never quoting what was held.
        when "comment.held"
          waiting = notification.subject.is_a?(Profile) ? PostComments.held_count(notification.subject) : 0
          case waiting
          when 0 then "Nothing is waiting for your review now"
          when 1 then "1 comment is waiting for your review"
          else "#{waiting} comments are waiting for your review"
          end
        end
      end

      def href_for(notification)
        data = notification.data.to_h
        post_path = "/@#{data['handle']}/p/#{data['post_code']}" if data["handle"].present? && data["post_code"].present?
        case notification.kind
        when "support.received" then "/earnings"
        when "post.not_published" then "/posts?status=draft"
        when "member.joined" then "/earnings/members"
        # Your page, with the list of who follows you open.
        when "follow.new" then current_user.profile ? "/@#{current_user.profile.handle}?followers=1" : nil
        when "post.liked" then post_path
        when "comment.new", "comment.reply" then post_path && "#{post_path}?comment=#{notification.subject_id}"
        # Your page, with the comments waiting for review open.
        when "comment.held" then data["handle"].present? ? "/@#{data['handle']}?held=1" : nil
        end
      end
    end
  end
end
