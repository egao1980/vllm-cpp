(in-package #:vllm-cpp/tests)

(deftest abi-pin
  ;; The Lisp structs and the vendored header must describe the same ABI.
  (let* ((header (asdf:system-relative-pathname "vllm-cpp" "include/vllm.h"))
         (line (with-open-file (in header)
                 (loop for l = (read-line in nil)
                       while l
                       when (search "#define VLLM_ABI_VERSION " l) return l)))
         (header-abi (and line (parse-integer line :start (+ (search "VERSION " line) 8)
                                                   :junk-allowed t))))
    (ok (eql header-abi vllm-cpp:+vllm-abi-version+) "constant matches include/vllm.h")
    (ok (= 30 vllm-cpp:+vllm-abi-version+) "upstream pinned at 2a2059c is ABI 30")))

(deftest device-codes
  (dolist (pair '((:auto 0) (:cpu 1) (:cuda 2) ("cuda" 2)))
    (ok (= (second pair) (vllm-cpp:device-code (first pair))))))

(deftest device-keyword-roundtrip
  (ok (eq :auto (vllm-cpp:device-keyword 0)))
  (ok (eq :cpu (vllm-cpp:device-keyword 1)))
  (ok (eq :cuda (vllm-cpp:device-keyword 2))))

(deftest default-device-matrix
  (dolist (row '(("linux" "amd64" nil nil :cuda)
                 ("linux" "amd64" "cpu" nil :auto)
                 ("linux" "amd64" "cuda" nil :cuda)
                 ("linux" "arm64" nil nil :auto)
                 ("linux" "arm64" nil "0.1.0+cuda" :cuda)
                 ("darwin" "arm64" nil nil :auto)
                 ("darwin" "arm64" nil "0.1.0+cuda" :cuda)
                 ("windows" "amd64" nil nil :auto)))
    (destructuring-bind (os arch flavor version expected) row
      (ok (eq expected (vllm-cpp::%default-device-for os arch flavor version))))))

(deftest default-device-env
  (let ((old-dev (or (uiop:getenv "VLLM_DEVICE") ""))
        (old-flav (or (uiop:getenv "VLLM_CPP_FLAVOR") "")))
    (unwind-protect
         (progn
           (setf (uiop:getenv "VLLM_DEVICE") "cuda")
           (ok (eq :cuda (vllm-cpp:default-device)))
           (setf (uiop:getenv "VLLM_DEVICE") "cpu")
           (ok (eq :cpu (vllm-cpp:default-device)))
           (setf (uiop:getenv "VLLM_DEVICE") "")
           (setf (uiop:getenv "VLLM_CPP_FLAVOR") "cpu")
           (ok (eq :auto (vllm-cpp:default-device))))
      (setf (uiop:getenv "VLLM_DEVICE") old-dev)
      (setf (uiop:getenv "VLLM_CPP_FLAVOR") old-flav))))

(deftest default-device-returns-keyword
  (ok (member (vllm-cpp:default-device) '(:auto :cpu :cuda))))

(deftest available-p-does-not-crash
  (ok (member (vllm-cpp:vllm-available-p) '(t nil))))

(deftest load-engine-without-model
  (cond ((not (vllm-cpp:vllm-available-p)) (skip "libvllm not present"))
        ;; an omitted :model-path falls back to these
        ((or (uiop:getenv "VLLM_MODEL_PATH") (uiop:getenv "VLLM_CPP_MODEL"))
         (skip "VLLM_MODEL_PATH / VLLM_CPP_MODEL is set"))
        (t (ok (signals (vllm-cpp:load-engine :model-path nil)
                        'vllm-cpp:vllm-missing-model)))))

(deftest embed-rejects-non-engine
  (ok (signals (vllm-cpp:embed "not-an-engine" "hi")
               'vllm-cpp:vllm-error)))

(deftest live-embed
  (let ((path (or (uiop:getenv "VLLM_EMBED_MODEL_PATH")
                  (uiop:getenv "VLLM_MODEL_PATH"))))
    (cond
      ((not (vllm-cpp:vllm-available-p))
       (skip "libvllm not present"))
      ((or (null path) (zerop (length path)))
       (skip "set VLLM_EMBED_MODEL_PATH for a live embed"))
      (t
       (let ((e (vllm-cpp:load-engine :model-path path)))
         (unwind-protect
              (handler-case
                  (multiple-value-bind (vecs dim tokens)
                      (vllm-cpp:embed e "hello")
                    (ok (consp vecs))
                    (ok (plusp dim))
                    (ok (= dim (length (first vecs))))
                    (ok (integerp tokens)))
                (vllm-cpp:vllm-error (err)
                  (skip (format nil "not a pooling checkpoint: ~a" err))))
           (vllm-cpp:free-engine e)))))))

(deftest live-complete
  (let ((path (uiop:getenv "VLLM_MODEL_PATH")))
    (cond
      ((not (vllm-cpp:vllm-available-p))
       (skip "libvllm not present"))
      ((or (null path) (zerop (length path)))
       (skip "set VLLM_MODEL_PATH for a live complete"))
      (t
       (let ((e (vllm-cpp:load-engine :model-path path)))
         (unwind-protect
              (multiple-value-bind (text reason)
                  (vllm-cpp:complete e "Reply with pong." :temperature 0 :max-tokens 32)
                (ok (stringp text))
                (ok (plusp (length text)))
                (ok (or (null reason) (stringp reason))))
           (vllm-cpp:free-engine e)))))))

;;; vllm-cpp#20: the KV pool and prefix-caching keys of LOAD-ENGINE.

(deftest prefix-caching-codes
  (ok (= 0 (vllm-cpp::%prefix-caching-code nil)))
  (ok (= 0 (vllm-cpp::%prefix-caching-code :default)))
  (ok (= 1 (vllm-cpp::%prefix-caching-code t)))
  (ok (= 1 (vllm-cpp::%prefix-caching-code :on)))
  (ok (= 2 (vllm-cpp::%prefix-caching-code :off)))
  (ok (signals (vllm-cpp::%prefix-caching-code :maybe) 'vllm-cpp:vllm-error)))

(deftest live-kv-pool-beyond-8192
  (let ((path (uiop:getenv "VLLM_MODEL_PATH")))
    (cond
      ((not (vllm-cpp:vllm-available-p))
       (skip "libvllm not present"))
      ((or (null path) (zerop (length path)))
       (skip "set VLLM_MODEL_PATH for a live load"))
      (t
       ;; 256 default blocks hold 8192 tokens: a 16384 context needs the pool
       ;; sized by NUM-BLOCKS (512 of 32 tokens, plus the null block).
       (let ((e (vllm-cpp:load-engine :model-path path :max-model-len 16384
                                      :num-blocks 513 :enable-prefix-caching :on)))
         (unwind-protect
              (ok (stringp (vllm-cpp:complete e "Reply with pong." :temperature 0 :max-tokens 8)))
           (vllm-cpp:free-engine e)))))))
