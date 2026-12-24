class CreateRekognitionUsages < ActiveRecord::Migration[8.1]
  def change
    create_table :rekognition_usages, primary_key: :month, id: :date do |t|
      t.bigint :attempts, null: false
      t.check_constraint "attempts >= 0", name: "rekognition_attempts_nonnegative"
    end
  end
end
