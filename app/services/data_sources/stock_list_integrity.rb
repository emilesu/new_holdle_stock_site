module DataSources
  # Full-market list entry points only. Never used for a selected stock,
  # a single provider symbol, BSE-specific or other scoped crawler.
  module StockListIntegrity
    class IncompleteList < StandardError; end
    ESTABLISHED_MARKET_MIN = 500
    MIN_RETAINED_FRACTION = 0.5

    def self.validate!(rows, market:, symbol_key:, name_key:)
      unless rows.is_a?(Array) && rows.any?
        raise IncompleteList, "#{market} 股票列表未取得有效数据"
      end
      symbols = rows.map { |row| row.is_a?(Hash) && row[symbol_key] }
      unless symbols.all? { |symbol| symbol.is_a?(String) && symbol.present? } &&
             rows.all? { |row| row.is_a?(Hash) && row[name_key].is_a?(String) && row[name_key].present? } &&
             symbols.uniq.size == symbols.size
        raise IncompleteList, "#{market} 股票列表证券身份缺失或重复"
      end

      # A large existing market returning only a tiny fraction is not reliable
      # full-market data. Leave all stored profiles unchanged for review. Small
      # initial installations/tests have no reliable historical baseline.
      baseline = Stock.where(market: market).count
      if baseline >= ESTABLISHED_MARKET_MIN && symbols.size < baseline * MIN_RETAINED_FRACTION
        raise IncompleteList, "#{market} 全量股票列表异常缩小（#{symbols.size}/#{baseline}），本次不入库"
      end
      rows
    end
  end
end
