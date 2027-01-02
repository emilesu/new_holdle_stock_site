require "digest"
require "uri"
require "json"
# Optional, code-reviewed editorial facts. Empty by default; no extraction,
# publication, writes, network lookups or change to QualityProfile visibility.
class ArchiveReviewedObservationRegistry
  SOURCE_HOSTS = %w[www.sec.gov sec.gov pdf.dfcfw.com www.cninfo.com.cn static.cninfo.com.cn].freeze
  def initialize(path: Rails.root.join('config/quality_archive_reviewed_events.json'))
    @path = path
  end

  def for(stock:, report_date:, content:)
    return nil unless File.file?(@path) && !File.symlink?(@path) && File.size(@path) <= 128.kilobytes
    rows = JSON.parse(File.read(@path))
    return nil unless rows.is_a?(Array)
    matches = rows.select do |row|
      next false unless row.is_a?(Hash) && row['security'] == stock.symbol && row['report_date'] == report_date &&
        row['state'] == 'approved' && row['invalidated_at'].nil? && row['snapshot_version'] == content.version_no &&
        row['snapshot_sha256'] == Digest::SHA256.hexdigest(content.markdown.to_s) &&
        %w[human independent_mentor].include?(row['review_kind']) && row['reviewed_at'].is_a?(String)
      reviewed = Date.iso8601(row['reviewed_at'])
      uri = URI.parse(row['source_url'].to_s)
      next false unless reviewed <= Date.current && reviewed >= Date.iso8601(report_date) && uri.scheme == 'https' &&
        SOURCE_HOSTS.include?(uri.host) && uri.userinfo.nil? && uri.port == 443 && uri.query.nil? && uri.fragment.nil? && uri.path.present?
      next false unless %w[event_type title value unit caption explanation source_section evidence_excerpt].all? { |k| row[k].is_a?(String) && row[k].present? }
      next false unless row['title'].length <= 45 && row['value'].length <= 20 && row['unit'].length <= 12 && row['caption'].length <= 100 && row['explanation'].length <= 320 && row['source_section'].length <= 100 && row['evidence_excerpt'].length <= 4000
      row['evidence_sha256'] == Digest::SHA256.hexdigest(row['evidence_excerpt'])
    rescue ArgumentError, URI::InvalidURIError
      false
    end
    return nil unless matches.one?
    matches.first.slice('event_type', 'title', 'value', 'unit', 'caption', 'explanation', 'source_url', 'source_section', 'reviewed_at')
  rescue JSON::ParserError, SystemCallError
    nil
  end
end
