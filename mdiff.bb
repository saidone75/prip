#!/usr/bin/env bb

;; Author: Marco Marini
;; Description: Compare decoded CD audio across extraction trials.
;; License: MIT (see LICENSE)
;; SPDX-License-Identifier: MIT

(require '[babashka.fs :as fs]
         '[babashka.process :as proc]
         '[clojure.java.io :as io]
         '[clojure.string :as str])
(import '[java.nio ByteBuffer ByteOrder]
        '[java.util Arrays])

(defn usage []
  (println "Usage: mdiff.bb [-f RIP_DIRECTORY] [--full]")
  (println "Compare WAV or FLAC audio still available in trial-a through trial-z.")
  (println "Summarize differences by time range. Use --full for per-sample TSV details."))

(defn tracks [root]
  (reduce
   (fn [result trial]
     (let [dir (fs/path root trial)
           wavs (when (fs/directory? dir) (fs/glob dir "*.wav"))
           flacs (when (fs/directory? (fs/path dir "flac"))
                   (fs/glob (fs/path dir "flac") "*.flac"))]
       ;; Prefer the original WAV when both representations exist.
       (reduce (fn [m file]
                 (let [name (str/replace (str (fs/file-name file))
                                         #"(?i)(\.cdda)?\.(wav|flac)$" "")]
                   (if (get-in m [name trial]) m (assoc-in m [name trial] file))))
               result (concat wavs flacs))))
   (sorted-map) (map #(str "trial-" (char %)) (range 97 123))))

(defn decode! [file pcm]
  (let [format (-> (proc/shell {:out :string} "ffprobe" "-v" "error"
                               "-select_streams" "a:0"
                               "-show_entries" "stream=sample_fmt,sample_rate,channels"
                               "-of" "csv=p=0" (str file))
                   :out str/trim (str/split #",") set)]
    (when-not (= #{"s16" "44100" "2"} format)
      (throw (ex-info (str "Expected 16-bit stereo audio at 44100 Hz: " file) {}))))
  (proc/shell "ffmpeg" "-nostdin" "-v" "error" "-y" "-i" (str file)
              "-map" "0:a:0" "-c:a" "pcm_s16le" "-f" "s16le" (str pcm)))

(defn timestamp [seconds]
  (format "%02d:%02d:%02d" (quot seconds 3600) (mod (quot seconds 60) 60) (mod seconds 60)))

(defn add-range [ranges second spread]
  (if-let [[start end samples peak] (peek ranges)]
    (if (<= second (inc end))
      (conj (pop ranges) [start second (inc samples) (max peak spread)])
      (conj ranges [second second 1 spread]))
    [[second second 1 spread]]))

(defn compare-samples [paths full]
  (let [streams (mapv #(io/input-stream (str %)) paths)
        votes (long-array (count paths))
        ranges (volatile! [])]
    (try
      (loop [offset 0 different 0 undecided 0 peak 0]
        (let [blocks (mapv #(.readNBytes % 65536) streams)
              n (alength (first blocks))]
          (if (zero? n)
            {:different different :undecided undecided :peak peak :votes (vec votes) :ranges @ranges}
            (if (every? #(Arrays/equals (first blocks) %) (rest blocks))
              (recur (+ offset n) different undecided peak)
              (let [buffers (mapv #(.order (ByteBuffer/wrap %) ByteOrder/LITTLE_ENDIAN) blocks)
                    [different undecided peak]
                    (reduce
                     (fn [[different undecided peak :as totals] i]
                       (let [levels (mapv #(.getShort ^ByteBuffer %) buffers)]
                         (if (apply = levels) totals
                           (let [sample (+ (quot offset 2) i)
                                 majority (some (fn [[level occurrences]]
                                                  (when (> (* 2 occurrences) (count paths)) level))
                                                (frequencies levels))
                                 spread (- (apply max levels) (apply min levels))]
                             (when (some? majority)
                               (doseq [[idx level] (map-indexed vector levels)
                                       :when (not= level majority)]
                                 (aset-long votes idx (inc (aget votes idx)))))
                             (if full
                               (printf "%.6f\t%s\t%s\t%d\t%s%n"
                                       (/ (quot sample 2) 44100.0)
                                       (if (even? sample) "L" "R")
                                       (str/join "\t" levels) spread (or majority "-"))
                               (vswap! ranges add-range (quot sample 88200) spread))
                             [(inc different) (if (nil? majority) (inc undecided) undecided)
                              (max peak spread)]))))
                     [different undecided peak] (range (quot n 2)))]
                (recur (+ offset n) different undecided peak))))))
      (finally (doseq [stream streams] (.close stream))))))

(defn check-track [tmp track copies full]
  (let [trials (sort (keys copies))]
    (println "\n# Track" track)
    (if (< (count trials) 2)
      (do (println "# Insufficient copies:" (first trials)) :unchecked)
      (let [paths (mapv #(fs/path tmp (str % ".pcm")) trials)]
        (doseq [[trial path] (map vector trials paths)]
          (decode! (copies trial) path))
        (let [sizes (mapv fs/size paths)
              hashes (mapv #(-> (proc/shell {:out :string} "sha256sum" (str %))
                                :out (str/split #"\s+" 2) first) paths)
              groups (->> (map vector hashes trials) (group-by first) vals
                          (map #(mapv second %)) (sort-by (juxt (comp - count) first)))
              majority (first groups)]
          (println "# Identical takes:" (str/join " | " (map #(str/join ", " %) groups)))
          (cond
            (not (every? #(and (pos? %) (zero? (mod % 4))) sizes))
            (do (println "# Empty or invalid stereo PCM") :unchecked)

            (= 1 (count groups))
            (do (println "# All available takes match. Keep" (first majority)) :match)

            :else
            (do
              (if (apply = sizes)
                (do
                  (when full
                    (println (str/join "\t" (concat ["seconds" "channel"] trials ["level_spread" "majority"]))))
                  (let [{:keys [different undecided peak votes ranges]} (compare-samples paths full)]
                    (println "# Differing samples:" different "| No sample majority:" undecided
                             "| Maximum level spread:" peak)
                    (doseq [[start end samples max-spread] ranges]
                      (printf "# %d differing samples in %s (max PCM level spread: %d)%n"
                              samples
                              (if (= start end) (timestamp start)
                                (str (timestamp start) "–" (timestamp end)))
                              max-spread))
                    (doseq [[trial outliers] (map vector trials votes)]
                      (println "#" trial "samples disagreeing with majority:" outliers))))
                (println "# Different PCM lengths in stereo frames:"
                         (str/join ", " (map #(str %1 "=" (quot %2 4)) trials sizes))
                         "| Sample comparison unavailable"))
              (if (> (* 2 (count majority)) (count trials))
                (println "# Keep" (first majority) "| Identical majority:" (str/join ", " majority))
                (println "# No reliable recommendation: no strict majority of identical takes."))
              :different)))))))

(try
  (let [full (boolean (some #{"--full"} *command-line-args*))
        args (vec (remove #{"--full"} *command-line-args*))]
    (cond
      (#{["-h"] ["--help"]} args) (usage)
      (or (empty? args) (and (= 2 (count args)) (= "-f" (first args))))
      (let [root (fs/absolutize (get args 1 "."))]
        (when-not (fs/directory? root) (throw (ex-info "Rip directory does not exist." {})))
        (doseq [tool ["ffmpeg" "ffprobe" "sha256sum"]]
          (when-not (fs/which tool) (throw (ex-info (str "Missing command: " tool) {}))))
        (let [found (tracks root)]
          (when (empty? found)
            (throw (ex-info "No trial audio found. Archived checksums cannot locate differences." {})))
          (let [unchecked (fs/with-temp-dir [tmp {}]
            (let [results (mapv (fn [[track copies]]
                                  (try [track (check-track tmp track copies full)]
                                       (catch Exception e
                                         (println "# Error:" track (ex-message e))
                                         [track :unchecked])))
                                found)]
              (println "\n# Differing tracks:" (str/join ", " (map first (filter #(= :different (second %)) results))))
              (println "# Totals:" (frequencies (map second results)))
              (some #(= :unchecked (second %)) results)))]
          (when unchecked (System/exit 1)))))
      :else (do (usage) (System/exit 1))))
  (catch Exception e
    (binding [*out* *err*] (println "[ERROR]" (ex-message e)))
    (System/exit 1)))
