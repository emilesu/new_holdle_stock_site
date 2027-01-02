class CreateVideoRegistrations < ActiveRecord::Migration[7.1]
  def change
    create_table :video_registrations do |t|
      t.references :user, null: false, index: { unique: true }, foreign_key: { on_delete: :cascade }
      t.string :source, limit: 8
      t.string :medium, limit: 7
      t.string :campaign, limit: 24
      t.datetime :captured_at
      t.timestamps
    end

    # All-null is a genuine signup with no eligible tag; partial/unknown tags are invalid.
    add_check_constraint :video_registrations, <<~SQL.squish, name: "video_registrations_valid_tag"
      (source IS NULL AND medium IS NULL AND campaign IS NULL AND captured_at IS NULL)
      OR
      (source IS NOT NULL AND medium IS NOT NULL AND campaign IS NOT NULL AND captured_at IS NOT NULL
       AND ((source IN ('bilibili','youtube') AND medium = 'video') OR (source = 'wechat' AND medium = 'article'))
       AND (campaign = 'ai_research_system' OR campaign ~ '^investment_lab_[0-9]{2,3}$'))
    SQL
  end
end
