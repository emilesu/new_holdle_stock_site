require "digest"

module DataSources
  # US currency metadata is trustworthy only for the exact values reviewed from
  # a unique source identity. The currency columns never encode validity; a
  # change to amounts/record identity invalidates evidence at read time, even
  # when the source flag or normal crawler is disabled.
  class UsFinancialCurrencyEvidence
    VERSION = 1
    MODELS = { income: IncomeStatement, balance: BalanceSheet, cash_flow: CashFlow, eps: FinancialIndicator }.freeze
    ASSOCIATIONS = { income: :income_statements, balance: :balance_sheets, cash_flow: :cash_flows, eps: :financial_indicators }.freeze
    IGNORE = %w[currency created_at updated_at].freeze
    EPS_KEYS = %w[id stock_id financial_report_id market report_date report_type period_type basic_eps].freeze

    def self.fingerprint(record, kind)
      attrs = record.attributes.except(*IGNORE)
      attrs = attrs.slice(*EPS_KEYS) if kind == :eps
      canonical = attrs.sort.to_h.transform_values do |value|
        case value
        when BigDecimal then value.to_s("F")
        when Date, Time, ActiveSupport::TimeWithZone then value.iso8601
        else value
        end
      end
      Digest::SHA256.hexdigest(JSON.generate(canonical))
    end

    def self.canonical_digest(rows)
      serialized = rows.map do |row|
        JSON.generate(row.to_h.sort_by { |key, _| key.to_s }.to_h)
      end.sort
      Digest::SHA256.hexdigest(JSON.generate(serialized))
    end

    def initialize(report, records: nil)
      @report = report
      @evidence = report.currency_evidence.is_a?(Hash) ? report.currency_evidence : {}
      @records = records || ASSOCIATIONS.transform_values do |association|
        candidates = report.public_send(association).select do |record|
          record.stock_id == report.stock_id && record.market == report.market && record.report_date == report.report_date &&
            record.period_type == report.period_type
        end
        candidates.one? ? candidates.first : nil
      end
    end

    def record(kind)
      @records[kind]
    end

    def metadata_present?
      @evidence.present? || @report.currency.present? || @records.values.compact.any? { |r| r.currency.present? }
    end

    def status(kind)
      return report_status if kind == :report
      record = @records[kind]
      entry = @evidence.dig("fields", kind.to_s)
      raw = record&.currency.to_s.strip.upcase.presence
      if raw.nil? && entry.nil?
        return invalid(@evidence["review_reason"]) if @evidence["state"] == "quarantined"
        return { state: "unknown", currency: nil, reason: nil }
      end
      return invalid(@evidence["review_reason"]) if @evidence["state"] == "quarantined"
      return invalid("币种未有独立核验凭据，待人工复核") unless evidence_header_valid? && entry.is_a?(Hash)
      return invalid(entry["reason"] || "币种来源未通过核验，待人工复核") unless entry["state"] == "verified"
      return invalid("已存币种与核验凭据不同，待人工复核") unless raw && raw == entry["currency"]
      return invalid("报告金额或关联已变化，币种待人工复核") unless record && self.class.fingerprint(record, kind) == entry["fingerprint"]

      { state: "verified", currency: raw, reason: nil }
    end

    def status_for(row)
      return status(:report) unless row
      kind = MODELS.key(row.class)
      return { state: "unknown", currency: nil, reason: nil } unless kind
      current = @records[kind]
      return invalid("报告关联已变化，币种待人工复核") unless current&.id == row.id
      status(kind)
    end

    def report_status
      raw = @report.currency.to_s.strip.upcase.presence
      return invalid(@evidence["review_reason"]) if @evidence["state"] == "quarantined"
      return { state: "unknown", currency: nil, reason: nil } unless raw
      return invalid("总报告币种未有独立核验凭据，待人工复核") unless evidence_header_valid? && @evidence["report_currency"] == raw

      states = MODELS.keys.map { |kind| status(kind) }
      return invalid("至少一项子表币种核验缺失或失效，待人工复核") unless states.all? { |s| s[:state] == "verified" && s[:currency] == raw }

      { state: "verified", currency: raw, reason: nil }
    end

    def existing_verified_fields
      return {} unless @evidence["fields"].is_a?(Hash)
      @evidence["fields"].select { |_, value| value["state"] == "verified" }
    end

    def quarantined?
      @evidence["state"] == "quarantined"
    end

    private

    def evidence_header_valid?
      @evidence["version"] == VERSION && @evidence["state"] == "reviewed" &&
        @evidence["identity_sha256"].to_s.match?(/\A[0-9a-f]{64}\z/) &&
        @evidence["source_sha256"].to_s.match?(/\A[0-9a-f]{64}\z/)
    end

    def invalid(reason)
      { state: "unverified", currency: nil, reason: reason.presence || "币种核验失效，待人工复核" }
    end
  end
end
