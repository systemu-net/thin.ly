# "Anna commented on your post" — or, when several came in, "3 new comments
# and 1 reply on thin.ly" (CREATOR_PAGES.md §3, phase 4). Sent by
# ActivityEmails, at most once an hour, with a one-click stop.
class ActivityMailer < ApplicationMailer
  def digest
    @user = User.includes(:profile).find(params[:user_id])
    @notices = Notification.where(id: params[:notification_ids], recipient_id: @user.id).newest_first.to_a
    return if @notices.empty?

    @origin = SalesMessages.app_origin
    @name = @user.profile&.display_name.presence || "there"
    @items = @notices.first(ActivityEmails::MAX_ITEMS).map { |notice| item(notice) }
    @more = @notices.size - @items.size
    @stop_url = "#{@origin}/email/comments/#{ActivityEmails.token_for(@user)}"
    headers["List-Unsubscribe"] = "<#{@stop_url}>"
    headers["List-Unsubscribe-Post"] = "List-Unsubscribe=One-Click"
    mail to: @user.email, subject: subject_line
  end

  private

  def item(notice)
    data = notice.data.to_h
    {
      who: data["name"].presence || "Someone",
      what: notice.kind == "comment.reply" ? "replied to your comment" : "commented on your post",
      excerpt: data["excerpt"].to_s,
      href: "#{@origin}/@#{data['handle']}/p/#{data['post_code']}?comment=#{notice.subject_id}"
    }
  end

  def subject_line
    return "#{@items.first[:who]} #{@items.first[:what]}" if @notices.size == 1

    comments = @notices.count { |notice| notice.kind == "comment.new" }
    replies = @notices.size - comments
    parts = []
    parts << "#{comments} new #{'comment'.pluralize(comments)}" if comments.positive?
    parts << "#{replies} #{comments.positive? ? '' : 'new '}#{'reply'.pluralize(replies)}" if replies.positive?
    "#{parts.join(' and ')} on thin.ly"
  end
end
