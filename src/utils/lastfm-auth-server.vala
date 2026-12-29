namespace G4 {

    //  Tiny loopback-only HTTP server used for the Last.fm web authorization
    //  redirect. It handles only /lastfm/callback and validates the pending
    //  token before notifying the manager.
    public class LastfmAuthServer : Object {
        public signal void token_received (string token);

        private uint _port = 43841;
        private string _path = "/lastfm/callback";
        private string _expected_token = "";
        private Soup.Server? _server = null;

        public LastfmAuthServer (uint port = 43841, string path = "/lastfm/callback") {
            _port = port;
            _path = path;
        }

        public uint port {
            get {
                return _port;
            }
        }

        public string callback_path {
            get {
                return _path;
            }
        }

        public string callback_url {
            owned get {
                return @"http://127.0.0.1:$(_port)$(_path)";
            }
        }

        public bool running {
            get {
                return _server != null;
            }
        }

        public void set_expected_token (string token) {
            _expected_token = token;
        }

        public bool start (out string error_message) {
            error_message = "";
            if (_server != null)
                return true;
            if (_port == 0 || _port > 65535) {
                error_message = _("Invalid Last.fm callback port");
                return false;
            }
            var server = new Soup.Server ("server-header", "g4music");
            server.add_handler (_path, handle_request);
            try {
                server.listen_local (_port, Soup.ServerListenOptions.IPV4_ONLY);
            } catch (Error e) {
                error_message = e.message;
                server.disconnect ();
                return false;
            }
            _server = server;
            return true;
        }

        public void stop () {
            if (_server != null) {
                ((!) _server).disconnect ();
                _server = null;
            }
        }

        private void handle_request (Soup.Server server, Soup.ServerMessage msg, string path,
                                     GLib.HashTable<string, string>? query) {
            if (path != _path) {
                send_text (msg, 404, _("Not Found"));
                return;
            }
            string token = "";
            if (query != null && ((!) query).contains ("token"))
                token = ((!) query)["token"];
            if (_expected_token.length == 0 || token.length == 0 || token != _expected_token) {
                send_text (msg, 400, _("Invalid authorization callback"));
                return;
            }
            send_text (msg, 200, _("Last.fm authorization complete. You can return to Gapless."));
            token_received (token);
        }

        private static void send_text (Soup.ServerMessage msg, uint status, string text) {
            msg.set_status (status, null);
            var bytes = new uint8[text.length];
            Memory.copy (bytes, text, text.length);
            msg.set_response ("text/plain; charset=utf-8", Soup.MemoryUse.COPY, bytes);
        }
    }
}
