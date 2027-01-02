class AddLastRoundBindingToUsageLogs < ActiveRecord::Migration[7.1]
  def change
    # Nullable for existing rows and old clients; no backfill or extra raw text.
    add_column :usage_logs, :billing_question_digest, :string, limit: 64
    add_column :usage_logs, :billing_round_explicit, :boolean
  end
end
