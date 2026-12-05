#!/usr/bin/env bb

;; Author: Marco Marini
;; Description: Repeat a CD track extraction until the audio reaches consensus.
;; License: MIT (see LICENSE)
;; SPDX-License-Identifier: MIT

(require '[babashka.fs :as fs]
         '[babashka.process :as proc]
         '[clojure.string :as str])

(defn usage []
  (println "Usage: rip-track.bb TRACK [-r MAX_ATTEMPTS]")
  (println "Stop after two identical initial reads or >=75% agreement among at least four successful reads.")
  (println "Default maximum: 12 attempts. Write attempts and logs to a new track<TRACK>-retry directory."))

(defn read-track! [track dir]
  (let [wav (fs/path dir "track.wav")
        result (proc/shell {:out :string :err :out :continue true
                            :extra-env {"LC_ALL" "C"}}
                           "cdparanoia" "-v" "-X" track (str wav))]
    (spit (str (fs/path dir "cdparanoia.log")) (:out result))
    (when-not (zero? (:exit result))
      (throw (ex-info (str "cdparanoia exited with " (:exit result)) {})))
    (let [hash (-> (proc/shell {:out :string} "ffmpeg" "-nostdin" "-v" "error" "-xerror"
                             "-i" (str wav) "-map" "0:a:0" "-c:a" "copy"
                             "-f" "hash" "-hash" "sha256" "-")
                   :out str/trim)]
      (when-not (and (> (fs/size wav) 44) (re-matches #"SHA256=[0-9a-f]{64}" hash))
        (throw (ex-info "No valid audio checksum generated" {})))
      (spit (str (fs/path dir "audio.sha256")) (str hash "\n"))
      {:hash hash :wav wav})))

(defn run! [track root limit]
  (fs/create-dir root)
  (loop [attempt 1 successful 0 groups {}]
    (if (> attempt limit)
      (do (println "No consensus after" limit "attempts." successful "successful reads.")
          1)
      (let [dir (fs/create-dir (fs/path root (format "attempt-%02d" attempt)))
            _ (println "Reading track" track "| attempt" attempt "of" limit)
            _ (flush)
            result (try (read-track! track dir)
                        (catch Exception e
                          (binding [*out* *err*]
                            (println "Attempt failed:" (ex-message e)))
                          nil))
            successful (if result (inc successful) successful)
            groups (if result (update groups (:hash result) (fnil conj []) (:wav result)) groups)
            matching (get groups (:hash result))]
        (when result
          (printf "Matching reads: %d/%d%n" (count matching) successful))
        (if (and result
                 (or (and (= successful 2) (= 2 (count matching)))
                     (and (>= successful 4) (>= (* 4 (count matching)) (* 3 successful)))))
          (do (printf "Consensus: %d/%d. Keep %s%n" (count matching) successful (first matching))
              0)
          (recur (inc attempt) successful groups))))))

(try
  (let [[track option max-attempts :as args] *command-line-args*]
    (if (#{"-h" "--help"} track)
      (usage)
      (let [limit (parse-long (or max-attempts "12"))]
        (when-not (and (or (= 1 (count args)) (and (= 3 (count args)) (= "-r" option))) (re-matches #"[1-9][0-9]*" (or track ""))
                       limit (>= limit 2))
          (usage)
          (throw (ex-info "Expected a positive track number and at least two attempts." {})))
        (doseq [tool ["cdparanoia" "ffmpeg"]]
          (when-not (fs/which tool)
            (throw (ex-info (str "Required command not found: " tool) {}))))
        (let [status (run! track (fs/absolutize (str "track" track "-retry")) limit)]
          (flush)
          (System/exit status)))))
  (catch Exception e
    (binding [*out* *err*] (println "[ERROR]" (ex-message e)))
    (System/exit 1)))
