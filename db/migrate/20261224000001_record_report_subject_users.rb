class RecordReportSubjectUsers < ActiveRecord::Migration[8.1]
  def up
    # Retain the conflict of interest even after a subject or user is deleted.
    add_column :reports, :subject_user_id, :bigint

    { "Profile" => "profiles", "Post" => "posts", "Comment" => "comments" }.each do |type, table|
      execute <<~SQL
        UPDATE reports SET subject_user_id = subjects.user_id
        FROM #{table} AS subjects
        WHERE reports.subject_type = '#{type}' AND reports.subject_id = subjects.id
      SQL
    end
  end

  def down
    remove_column :reports, :subject_user_id
  end
end
