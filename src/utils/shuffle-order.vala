namespace G4 {

    public class ShuffleOrder : Object {
        private const int MAX_HISTORY = 64;

        private int _size = -1;
        private int[] _pool = {};
        private int _pool_length = 0;
        private int[] _history = new int[MAX_HISTORY];
        private int _history_length = 0;

        public void reset () {
            _size = -1;
            _pool_length = 0;
            _history_length = 0;
        }

        public ShuffleOrder clone () {
            var copy = new ShuffleOrder ();
            copy._size = _size;
            copy._pool = new int[_pool_length];
            for (var i = 0; i < _pool_length; i++)
                copy._pool[i] = _pool[i];
            copy._pool_length = _pool_length;
            copy._history_length = _history_length;
            for (var i = 0; i < _history_length; i++)
                copy._history[i] = _history[i];
            return copy;
        }

        public bool exhausted (int size) {
            return _size == size && _pool_length == 0;
        }

        public int next (int size, int current) {
            if (size <= 0)
                return -1;
            if (size == 1)
                return 0;

            if (_size != size) {
                _size = size;
                build_pool (current);
            } else if (_pool_length == 0) {
                build_pool (current);
            }

            //  Take an index other than the current one
            var index = -1;
            for (var i = _pool_length - 1; i >= 0; i--) {
                if (_pool[i] != current) {
                    index = _pool[i];
                    _pool[i] = _pool[_pool_length - 1];
                    _pool_length--;
                    break;
                }
            }
            if (index < 0) {
                build_pool (current);
                if (_pool_length > 0) {
                    _pool_length--;
                    index = _pool[_pool_length];
                }
            }
            return index < 0 ? 0 : index;
        }

        public void remove (int index) {
            if (index < 0)
                return;
            for (var i = _pool_length - 1; i >= 0; i--) {
                if (_pool[i] == index) {
                    _pool[i] = _pool[_pool_length - 1];
                    _pool_length--;
                    return;
                }
            }
        }

        public void remember (int index) {
            if (index < 0)
                return;
            if (_history_length == MAX_HISTORY) {
                for (var i = 1; i < _history_length; i++)
                    _history[i - 1] = _history[i];
                _history_length--;
            }
            _history[_history_length] = index;
            _history_length++;
        }

        public int previous (int size) {
            while (_history_length > 0) {
                _history_length--;
                var index = _history[_history_length];
                if (index >= 0 && index < size)
                    return index;
            }
            return -1;
        }

        private void build_pool (int current) {
            _pool = new int[_size];
            _pool_length = 0;
            for (var i = 0; i < _size; i++) {
                if (i != current) {
                    _pool[_pool_length] = i;
                    _pool_length++;
                }
            }
            //  Fisher-Yates shuffle
            for (var i = _pool_length - 1; i > 0; i--) {
                var j = Random.int_range (0, i + 1);
                var tmp = _pool[i];
                _pool[i] = _pool[j];
                _pool[j] = tmp;
            }
        }
    }
}
