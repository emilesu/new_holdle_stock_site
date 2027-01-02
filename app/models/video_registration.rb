# One row per actual public signup while attribution is enabled. Null tag = direct/unknown.
# Deliberately no user-facing identity fields or anonymous visit records.
class VideoRegistration < ApplicationRecord
  belongs_to :user

  validate :valid_tag

  private

  def valid_tag
    return if [source, medium, campaign, captured_at].all?(&:nil?)
    return if captured_at.present? && VideoAttribution.valid_tag?(source, medium, campaign)

    errors.add(:base, "Invalid video registration tag")
  end
end
