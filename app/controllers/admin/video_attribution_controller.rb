module Admin
  class VideoAttributionController < BaseController
    def index
      # Fixed enum only; malicious/non-scalar parameters fall back to default.
      @days = %w[7 30 90].include?(params[:days]) ? params[:days].to_i : 7
      @report = VideoAttributionReport.call(days: @days)
      response.headers["Cache-Control"] = "private, no-store"
      response.headers["Referrer-Policy"] = "strict-origin"
    end
  end
end
