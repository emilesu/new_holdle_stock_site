# Only a genuinely charged ordinary round can continue at zero balance.
# This is not a new allowance: the deadline is anchored to its first actual
# charge, and zero-balance checks run again under the key lock at confirmation.
module FinalAiRound
  TOOLS = %w[holdle_get_rules holdle_ask].freeze
  UUID = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i
  DIGEST = /\A[0-9a-f]{64}\z/
  WINDOW = 60.minutes

  module_function

  def validated_binding(tool:, round_id:, question:, digest:, explicit:)
    return {} unless TOOLS.include?(tool) && question.is_a?(String) && question.present?
    return {} unless explicit == true && round_id.is_a?(String) && UUID.match?(round_id)
    return {} unless digest.is_a?(String) && DIGEST.match?(digest)

    { billing_question_digest: digest, billing_round_explicit: true }
  end

  def matches_request?(log, api_key:, tool:, round_id:, digest:, explicit:)
    log.api_key_id == api_key.id && log.tool_name == tool &&
      log.round_id == round_id && log.billing_question_digest == digest &&
      log.billing_round_explicit == explicit && log.status != "released"
  end

  def eligible?(api_key:, tool:, round_id:, digest:, explicit:, now: Time.current)
    return false unless TOOLS.include?(tool) && explicit == true &&
                        round_id.is_a?(String) && UUID.match?(round_id) &&
                        digest.is_a?(String) && DIGEST.match?(digest)

    successful = UsageLog.where(api_key_id: api_key.id, status: %w[confirmed merged])
                         .where.not(confirmed_at: nil)
                         .order(confirmed_at: :desc, id: :desc)
    most_recent = successful.first
    anchor = successful.where(status: "confirmed", consumed: 1).first
    return false unless anchor && most_recent
    return false unless now >= anchor.confirmed_at && now - anchor.confirmed_at <= WINDOW

    # Neither an unrelated latest success nor an old charged UUID can revive a
    # round, and a history replay remains a separate billing contract.
    [anchor, most_recent].all? do |log|
      TOOLS.include?(log.tool_name) &&
        log.round_id_source == UsageLog::ROUND_ID_SOURCE_CALLER &&
        log.round_id == round_id && log.billing_round_explicit == true &&
        log.billing_question_digest == digest
    end
  end
end
