# First valid landing tag in existing Rails session; no anonymous visit table or new cookie.
module VideoAttribution
  SESSION_KEY = :holdle_registration_video_tag
  TTL = 7.days
  TAG_KEYS = %w[utm_source utm_medium utm_campaign].freeze
  MEDIUM_FOR_SOURCE = { "bilibili" => "video", "youtube" => "video", "wechat" => "article" }.freeze
  CAMPAIGN = /\A(?:ai_research_system|investment_lab_[0-9]{2,3})\z/
  PUBLIC_LANDINGS = %w[/ /ai-assistant /courses /join /plans /articles /video].freeze
  PREFETCH_HEADERS = %w[Purpose Sec-Purpose X-Purpose X-Sec-Purpose X-Moz].freeze

  module_function

  # Set both the flag and the actual first launch timestamp (ISO8601 with timezone).
  # Missing or malformed config fails closed rather than creating an ambiguous cohort.
  def launch_at
    value = ENV["HOLDLE_VIDEO_ATTRIBUTION_START_AT"].to_s
    return nil unless value.match?(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:Z|[+-]\d{2}:\d{2})\z/)

    Time.iso8601(value)
  rescue ArgumentError
    nil
  end

  def enabled?(now: Time.current)
    ENV["HOLDLE_VIDEO_ATTRIBUTION_ENABLED"] == "1" && launch_at.present? && now >= launch_at
  end

  def valid_tag?(source, medium, campaign)
    source.is_a?(String) && medium.is_a?(String) && campaign.is_a?(String) &&
      MEDIUM_FOR_SOURCE[source] == medium && CAMPAIGN.match?(campaign)
  end

  def clear(session)
    session.delete(SESSION_KEY)
  end

  # Only after a successful HTML response from the explicitly allowed public landing routes.
  def capture(request:, response:, session:, public_article: false, now: Time.current)
    return unless enabled?(now: now)
    # Expired/malformed tags must be cleaned even on a visit without marketing
    # parameters, so ordinary active sessions do not retain them beyond TTL.
    existing = valid_marker(session[SESSION_KEY], now: now)
    clear(session) if session.key?(SESSION_KEY) && !existing

    return unless request.get? && response.status == 200 && response.media_type == "text/html"
    return unless PUBLIC_LANDINGS.include?(request.path) || (public_article && request.path.match?(/\A\/articles\/[0-9]+\z/))
    return if PREFETCH_HEADERS.any? { |header| request.headers[header].to_s.match?(/prefetch|prerender|preload/i) }

    tag = parse_tag(request.query_string)
    return unless tag
    return if existing

    session[SESSION_KEY] = tag.merge("captured_at" => now.to_i)
  end

  # Strictly three scalar keys, no duplicates, additional parameters, nested values,
  # raw URL/referrer fallback, or POST/query injection at the registration endpoint.
  def parse_tag(query)
    return unless query.is_a?(String) && query.bytesize <= 250

    pairs = URI.decode_www_form(query)
    return unless pairs.length == 3 && pairs.map(&:first).sort == TAG_KEYS.sort

    values = pairs.to_h
    source, medium, campaign = values.values_at("utm_source", "utm_medium", "utm_campaign")
    return unless valid_tag?(source, medium, campaign)

    { "source" => source, "medium" => medium, "campaign" => campaign }
  rescue ArgumentError, EncodingError
    nil
  end

  def valid_marker(marker, now: Time.current)
    return unless marker.is_a?(Hash) && marker.keys.all? { |key| key.is_a?(String) } && marker.keys.sort == %w[campaign captured_at medium source]
    return unless valid_tag?(marker["source"], marker["medium"], marker["campaign"])
    timestamp = marker["captured_at"]
    return unless timestamp.is_a?(Integer) && launch_at && timestamp >= launch_at.to_i
    return unless (0..TTL.to_i).cover?(now.to_i - timestamp)

    {
      source: marker["source"], medium: marker["medium"], campaign: marker["campaign"],
      captured_at: Time.at(timestamp)
    }
  end

  # Invoked only on genuine new persisted public signup, before Devise/OAuth sign-in rotates
  # the session. A failed signup doesn't consume its marker. An existing user never gets a row.
  def record_signup(user:, session:, signed_in_before:, now: Time.current)
    return unless user.persisted? && user.previously_new_record?

    marker = clear(session)
    return if signed_in_before || !enabled?(now: now)
    return unless user.created_at >= launch_at && user.created_at <= now

    attrs = valid_marker(marker, now: now) || {}
    # Savepoint (even if called inside a wrapping transaction); catch errors only OUTSIDE it.
    # An attribution failure cannot leave a PostgreSQL transaction aborted or block signup.
    VideoRegistration.transaction(requires_new: true) do
      VideoRegistration.create!(user: user, **attrs)
    end
  rescue ActiveRecord::RecordNotUnique
    # Unique user_id prevents replay/duplicate writes; never replace an existing tag.
    nil
  rescue ActiveRecord::ActiveRecordError => error
    Rails.logger.warn("[VideoAttribution] signup recording skipped: #{error.class.name}")
    nil
  end
end
