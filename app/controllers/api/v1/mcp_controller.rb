module Api
  module V1
    # T7 计费后台：MCP 服务三步扣次接口（接口契约硬约束，见 03_T7计费后台设计_v0.2.md）
    #   precheck → 校验 key + 预占（记日志）→ MCP 检索 → confirm（幂等扣次）/ release（释放）
    class McpController < ApplicationController
      skip_before_action :verify_authenticity_token
      before_action :verify_service_token

      # ① 预检 + 预占
      def precheck
        return render json: { ok: false, error: "request_id 缺失" }, status: 400 if params[:request_id].blank?

        api_key = find_by_plain_key(params[:api_key])
        return render json: { ok: false, error: "key 已停用" }, status: 403 if api_key&.status == "disabled"
        return render json: { ok: false, error: "key 无效" }, status: 401 unless api_key&.active?
        tool_name = params[:tool_name].to_s.strip.presence
        round_id = params[:round_id].to_s.strip.presence
        question = params[:question].to_s.strip.presence
        binding = FinalAiRound.validated_binding(
          tool: tool_name, round_id: round_id, question: question,
          digest: params[:billing_question_digest], explicit: params[:billing_round_explicit]
        )
        ordinary_zero_continuation = false
        if !api_key.unlimited? && api_key.quota_remaining <= 0
          # A history replay retry is safe only for the identical content-bound
          # round that was most recently charged. Do not allow other zero-quota
          # requests or the legacy generated-round fallback.
          retry_round = params[:round_id].to_s.strip.presence
          last = UsageLog.where(api_key_id: api_key.id, status: %w[confirmed merged])
                         .order(confirmed_at: :desc).first
          same_replay = params[:tool_name] == "holdle_history_replay" &&
                        retry_round && last&.tool_name == "holdle_history_replay" &&
                        last.round_id_source == UsageLog::ROUND_ID_SOURCE_CALLER &&
                        last.round_id == retry_round
          ordinary_zero_continuation = FinalAiRound.eligible?(
            api_key: api_key, tool: tool_name, round_id: round_id,
            digest: binding[:billing_question_digest], explicit: binding[:billing_round_explicit]
          )
          return render json: { ok: false, error: "免费体验次数已用完，可升级会员长期使用" }, status: 402 unless same_replay || ordinary_zero_continuation
        end

        # 预占：记录 usage_log（request_id 幂等；并发下唯一索引兜底，冲突则取已存在记录）
        begin
          log = UsageLog.find_or_create_by!(request_id: params[:request_id]) do |l|
            l.api_key = api_key
            l.user = api_key.user
            l.status = "precheck"
            l.ip = request.remote_ip
            l.question = question
            l.tool_name = tool_name
            l.round_id = round_id
            l.assign_attributes(binding)
          end
        rescue ActiveRecord::RecordNotUnique
          log = UsageLog.find_by!(request_id: params[:request_id])
        rescue ActiveRecord::RecordInvalid
          return render json: { ok: false, error: "请求参数无效" }, status: 400
        end

        # At zero balance an existing request ID cannot substitute a different
        # log or an already released reservation for the strictly bound request.
        if ordinary_zero_continuation && !FinalAiRound.matches_request?(
          log, api_key: api_key, tool: tool_name, round_id: round_id,
          digest: binding[:billing_question_digest], explicit: binding[:billing_round_explicit]
        )
          return render json: { ok: false, error: "免费体验次数已用完，可升级会员长期使用" }, status: 402
        end

        render json: { ok: true, plan: api_key.plan_code, remaining: api_key.quota_remaining, request_id: params[:request_id] }
      end

      # ③ 确认扣次（幂等，同一 request_id 只扣一次；90s 滑动窗口：同 key 连续 confirm ≤90s 合并同回合不扣费）
      def confirm
        log = UsageLog.find_by(request_id: params[:request_id])
        return render json: { ok: false, error: "request 不存在" }, status: 404 unless log

        # Validate the reservation owner even for an idempotent terminal retry.
        api_key = log.api_key
        return render json: { ok: false, error: "key 与预占不一致" }, status: 400 unless key_matches?(params[:api_key], api_key)
        return render json: { ok: true, already_processed: true } if log.status.in?(%w[confirmed merged])
        return render json: { ok: false, error: "request 已释放" }, status: 400 if log.status == "released"

        # 窗口判断 + 扣次整体放进 with_lock：行锁串行化同一 key 的 confirm，
        # 既杜绝并发双扣（decrement_quota! 丢更新），也保证窗口判定不并发竞态
        result = ApiKey.transaction do
          api_key.with_lock do
            # 锁内重载 log 并二次校验终态：防并发同 request_id 双 confirm 时，
            # 后到者把先到者已 confirmed/merged 的记录误当 precheck 覆盖改写
            log.reload
            next { already_processed: true } if log.status.in?(%w[confirmed merged])
            next { released: true } if log.status == "released"

            # 回合判定：round_id 优先（MCP 侧同一次用户提问复用同一 round_id），90s 滑动窗口仅兜底旧 agent
            # last = 该 key 最近一条 confirmed/merged 记录（窗口参照，含 merged 不误拆长链）
            last = UsageLog.where(api_key_id: api_key.id)
                           .where(status: %w[confirmed merged])
                           .order(confirmed_at: :desc).first

            # round_id 优先取 precheck 落库值（契约：MCP 在 precheck 透传），confirm 单独携带时兜底
            #（防御：precheck 未传而 confirm 传的场景，避免判定退化为时间窗口）
            current_round_id = log.round_id.presence || params[:round_id].presence

            # 兜底补写 question：precheck 未传时用 confirm 携带的 question（双端配合，
            # 防新 agent 每轮首请求 precheck 不带 question 导致提问分析缺文本）
            question_fill = log.question.presence || params[:question].to_s.strip.presence

            if log.tool_name == "holdle_history_replay"
              # The replay service binds its round to the data hash. Never merge
              # a new simulation into an unrelated legacy 90s question.
              if current_round_id.blank?
                log.update!(status: "released", consumed: 0)
                next { released: true }
              end
              if last && last.tool_name == "holdle_history_replay" &&
                 last.round_id_source == UsageLog::ROUND_ID_SOURCE_CALLER &&
                 last.round_id == current_round_id
                log.update!(status: "merged", consumed: 0, confirmed_at: Time.current,
                            round_id: current_round_id, round_id_source: UsageLog::ROUND_ID_SOURCE_CALLER, question: question_fill)
                next { merged: true, remaining: api_key.quota_remaining, round_id: current_round_id }
              end
              if !api_key.unlimited? && api_key.quota_remaining <= 0
                log.update!(status: "released", consumed: 0)
                next { quota_exhausted: true }
              end
              api_key.decrement_quota!
              api_key.touch(:last_used_at)
              log.update!(status: "confirmed", consumed: 1, confirmed_at: Time.current,
                          round_id: current_round_id, round_id_source: UsageLog::ROUND_ID_SOURCE_CALLER, question: question_fill)
              next { merged: false, remaining: api_key.quota_remaining, round_id: current_round_id }
            end

            # A formerly positive precheck may reach confirmation after another
            # request used the last quota. Do not let any legacy merge branch
            # bypass the same full-question, explicit-UUID, fixed-window check.
            if !api_key.unlimited? && api_key.quota_remaining <= 0
              if FinalAiRound.eligible?(
                api_key: api_key, tool: log.tool_name, round_id: log.round_id,
                digest: log.billing_question_digest, explicit: log.billing_round_explicit
              )
                log.update!(status: "merged", consumed: 0, confirmed_at: Time.current,
                            round_id: log.round_id, round_id_source: UsageLog::ROUND_ID_SOURCE_CALLER, question: question_fill)
                next { merged: true, remaining: 0, round_id: log.round_id }
              end
              log.update!(status: "released", consumed: 0)
              next { quota_exhausted: true }
            end

            if last && last.round_id_source == UsageLog::ROUND_ID_SOURCE_GENERATED && (Time.current - last.confirmed_at) <= 90.seconds
              # 场景 A（方案③，round_id 多扣次兜底）：上一条 confirmed/merged 是 Rails 兜底生成的
              #（调用方未传 round_id，如 holdle_get_rules 每轮首请求），90s 内本请求并入上一条，防
              # #262/#263 式「get_rules 未传 + ask 传新 UUID」一题两扣。注意：本分支先于「分支② 防
              # 连问白嫖」判定，窗口内显式传新 round_id 的真实新提问亦会并入不扣费——这是有意取舍
              #（宁可少扣不可多扣，见方案文档约束②），勿改成仅未传才合并。
              # round_id 沿用上一条保持同回合，报表回填可关联。老数据 source=NULL 不触发，不回改历史。
              log.update!(status: "merged", consumed: 0, confirmed_at: Time.current,
                          round_id: last.round_id, round_id_source: UsageLog::ROUND_ID_SOURCE_GENERATED, question: question_fill)
              { merged: true, remaining: api_key.quota_remaining, round_id: last.round_id }
            elsif current_round_id && last && last.round_id == current_round_id
              # ① 同 round_id → 同回合，合并不扣费（覆盖复盘长链：检索→跑数据→补充检索间隔可 >90s）
              log.update!(status: "merged", consumed: 0, confirmed_at: Time.current,
                          round_id: current_round_id, round_id_source: last.round_id_source, question: question_fill)
              { merged: true, remaining: api_key.quota_remaining, round_id: current_round_id }
            elsif current_round_id
              # ② 新回合：预检后可能已被并发回合用完最后一次，锁内再确认。
              if !api_key.unlimited? && api_key.quota_remaining <= 0
                log.update!(status: "released", consumed: 0)
                next { quota_exhausted: true }
              end
              api_key.decrement_quota!
              api_key.touch(:last_used_at)
              log.update!(status: "confirmed", consumed: 1, confirmed_at: Time.current,
                          round_id: current_round_id, round_id_source: UsageLog::ROUND_ID_SOURCE_CALLER, question: question_fill)
              { merged: false, remaining: api_key.quota_remaining, round_id: current_round_id }
            elsif last && (Time.current - last.confirmed_at) <= 90.seconds
              # ③ 未传 round_id（旧 agent）→ 90s 滑动窗口兜底合并，沿用 last.round_id 及其来源标记
              log.update!(status: "merged", consumed: 0, confirmed_at: Time.current,
                          round_id: last.round_id, round_id_source: last.round_id_source, question: question_fill)
              { merged: true, remaining: api_key.quota_remaining, round_id: last.round_id }
            else
              # ④ 未传 round_id 且超 90s → 新回合，round_id 由 Rails 生成兜底（标 generated 供场景 A 识别）
              round_id = SecureRandom.uuid
              if !api_key.unlimited? && api_key.quota_remaining <= 0
                log.update!(status: "released", consumed: 0)
                next { quota_exhausted: true }
              end
              api_key.decrement_quota!
              api_key.touch(:last_used_at)
              log.update!(status: "confirmed", consumed: 1, confirmed_at: Time.current,
                          round_id: round_id, round_id_source: UsageLog::ROUND_ID_SOURCE_GENERATED, question: question_fill)
              { merged: false, remaining: api_key.quota_remaining, round_id: round_id }
            end
          end
        end

        if result[:already_processed]
          render json: { ok: true, already_processed: true }
        elsif result[:quota_exhausted]
          render json: { ok: false, error: "次数已被其他回合用完", quota_exhausted: true, remaining: 0, consumed: 0 }, status: 402
        elsif result[:released]
          render json: { ok: false, error: "request 已释放" }, status: 400
        elsif result[:merged]
          render json: { ok: true, consumed: 0, merged: true, remaining: result[:remaining], round_id: result[:round_id] }
        else
          render json: { ok: true, consumed: 1, remaining: result[:remaining], round_id: result[:round_id] }
        end
      end

      # ④ 释放预占（检索失败，不扣费；幂等）。confirmed/merged 为终态，不再改动
      def release
        log = UsageLog.find_by(request_id: params[:request_id])
        log.update!(status: "released") if log && !log.status.in?(%w[confirmed merged])
        render json: { ok: true, released: true }
      end

      private

      def find_by_plain_key(plain)
        return nil if plain.blank?
        ApiKey.find_by(key_hash: Digest::SHA256.hexdigest(plain))
      end

      # 校验请求中的明文 key 是否就是预占时绑定的 key
      def key_matches?(plain, api_key)
        plain.present? && Digest::SHA256.hexdigest(plain) == api_key.key_hash
      end

      def verify_service_token
        token = request.headers["Authorization"].to_s.remove("Bearer ")
        return if token.present? && token == ENV["MCP_SERVICE_TOKEN"]

        render json: { ok: false, error: "unauthorized" }, status: 401
      end
    end
  end
end
