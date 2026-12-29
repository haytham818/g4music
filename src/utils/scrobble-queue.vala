namespace G4 {

    public const string SERVICE_LASTFM = "lastfm";
    public const string SERVICE_LISTENBRAINZ = "listenbrainz";

    //  One pending scrobble / listen. Also defined in the SQLite queue table.
    public class ScrobbleEntry : Object {
        public int64 id = 0;
        public string service = SERVICE_LASTFM;
        public string session_key = "";
        public string artist = "";
        public string track = "";
        public string album = "";
        public string album_artist = "";
        public int64 duration_s = 0;
        public int64 timestamp = 0;
        public int64 attempts = 0;
        public int64 next_retry_at = 0;
        public string last_error = "";
        public int64 created_at = 0;
    }

    public enum ScrobbleFailureKind {
        NONE,
        NEEDS_REAUTH,
        RATE_LIMIT,
        CONFIG_ERROR,
        RETRYABLE
    }

    public enum FlushReschedule {
        NONE,
        IMMEDIATE,
        AT_RATE_LIMIT,
        AT_NEXT
    }

    //  Error classification and backoff policy shared by the Last.fm service
    //  and its unit tests. Delays are in seconds.
    public class ScrobblePolicy : Object {
        public int64[] retry_delays_s = new int64[] { 15, 30, 60, 120, 300, 900, 1800, 3600 };
        public int64 rate_limit_delay_s = 300;
        public int64 daily_limit_delay_s = 6 * 3600;
        public double jitter_fraction = 0.2;

        public ScrobblePolicy () {
        }

        public static bool is_needs_reauth (int error_code) {
            return error_code == 9;
        }

        public static bool is_rate_limit (int error_code, uint http_status) {
            return error_code == 29 || http_status == 429;
        }

        public static bool is_retryable_transport (int error_code, bool network_error, uint http_status) {
            if (network_error || http_status >= 500)
                return true;
            if (http_status == 408 || http_status == 425)
                return true;
            return error_code == 8 || error_code == 11 || error_code == 16;
        }

        public static bool is_config_error (int error_code, bool network_error, uint http_status) {
            if (is_needs_reauth (error_code) || is_rate_limit (error_code, http_status)
                    || is_retryable_transport (error_code, network_error, http_status))
                return false;
            //  Only explicit credential/permission failures stop the queue.
            //  Unknown 4xx responses and unknown API errors use finite backoff.
            if (error_code == 10 || error_code == 13 || error_code == 26
                    || error_code == 32 || error_code == 33)
                return true;
            if (http_status == 401 || http_status == 403)
                return true;
            return false;
        }

        public static ScrobbleFailureKind classify_failure (int error_code, bool network_error,
                                                              uint http_status) {
            if (is_needs_reauth (error_code))
                return ScrobbleFailureKind.NEEDS_REAUTH;
            if (is_rate_limit (error_code, http_status))
                return ScrobbleFailureKind.RATE_LIMIT;
            if (is_config_error (error_code, network_error, http_status))
                return ScrobbleFailureKind.CONFIG_ERROR;
            return ScrobbleFailureKind.RETRYABLE;
        }

        //  0..4 are either accepted (0) or permanently ignored (1..4) by
        //  Last.fm; 5 means the daily limit was reached and must be retried.
        public static bool ignored_should_delete (int code) {
            return code >= 0 && code <= 4;
        }

        public static bool ignored_should_defer_daily_limit (int code) {
            return code == 5;
        }

        public static bool ignored_code_is_unknown (int code) {
            return code < 0 || code > 5;
        }

        public int64 base_delay_for_attempt (int64 attempt_number) {
            if (retry_delays_s.length == 0)
                return 15;
            int index = (int) (attempt_number > 1 ? attempt_number - 1 : 0);
            if (index < 0)
                index = 0;
            if (index >= retry_delays_s.length)
                index = retry_delays_s.length - 1;
            int64 delay = retry_delays_s[index];
            return delay > 1 ? delay : 1;
        }

        public int64 apply_jitter (int64 delay_s) {
            if (delay_s <= 0)
                return 0;
            if (jitter_fraction <= 0.0)
                return delay_s;
            //  Deterministic-enough multiplier in [1 - jitter, 1 + jitter].
            double jitter = jitter_fraction;
            if (jitter > 0.9)
                jitter = 0.9;
            double r = Random.next_double ();
            double factor = 1.0 + (r * 2.0 - 1.0) * jitter;
            int64 result = (int64) ((double) delay_s * factor);
            return result > 1 ? result : 1;
        }

        public int64 delay_for_unknown_ignored (int64 attempt_number) {
            int64 delay = base_delay_for_attempt (attempt_number);
            return apply_jitter (delay);
        }

        //  Decides what a finished flush round should schedule next. Only an
        //  explicit `flush_again` flag (set when new work arrives while a
        //  flush is in progress) may trigger an immediate re-run; a plain
        //  backoff or daily-limit deferral must not be bypassed by remaining
        //  due entries. The flag is consumed (cleared) by this call.
        public static FlushReschedule decide_flush_reschedule (ref bool flush_again,
                                                               int64 now,
                                                               bool rate_limited,
                                                               int64 rate_limit_until,
                                                               bool schedule_next,
                                                               int64 next_at) {
            bool again = flush_again;
            flush_again = false;
            if (rate_limited && rate_limit_until > now)
                return FlushReschedule.AT_RATE_LIMIT;
            if (again)
                return FlushReschedule.IMMEDIATE;
            if (schedule_next)
                return next_at <= now ? FlushReschedule.IMMEDIATE : FlushReschedule.AT_NEXT;
            return FlushReschedule.NONE;
        }

        public int64 delay_for_error (int error_code, bool network_error, uint http_status, int64 attempt_number) {
            if (is_rate_limit (error_code, http_status)) {
                int64 delay = rate_limit_delay_s;
                if (delay < 60)
                    delay = 60;
                return apply_jitter (delay);
            }
            if (is_retryable_transport (error_code, network_error, http_status)) {
                int64 delay = base_delay_for_attempt (attempt_number);
                return apply_jitter (delay);
            }
            if (is_config_error (error_code, network_error, http_status)
                    || is_needs_reauth (error_code))
                return 0;
            int64 delay = base_delay_for_attempt (attempt_number);
            return apply_jitter (delay);
        }
    }
}
