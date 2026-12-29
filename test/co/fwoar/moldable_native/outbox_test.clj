(ns co.fwoar.moldable-native.outbox-test
  "A port's part in writes, played against the core as built (test/outbox.mjs: node
  evaluates the bundle as JavaScriptCore does, holds the outbox, keeps what it is told
  to keep, makes the ids, carries the requests and hands the answers back; a server
  stands beside it that compares before it sets and remembers each write's id). What is
  held here is what spec/sync/SyncWrites.tla asks of the device, of the real core: a
  write made while the server is away is kept and sent when it is back, the app killed
  in between; an answer lost, or come twice, changes nothing; a write the server did not
  take is a draft until it is sent again or discarded; a write names the pairing it is
  sent under — and is not sent while the device cannot name it — and one that arrives
  late, or whose refusal does, after the device was paired again is neither made behind
  a draft nor taken for a refusal of this pairing; a name on an answer to a request made
  under a pairing since left is not heard, and a refusal that names another pairing than
  the sending did moves the device to it;
  the copy shows the device's own writes at once and is itself never changed by them.

  It tests the bundle as built: run ./build.sh first."
  (:require [clojure.data.json :as json]
            [clojure.test :refer [deftest is testing]]
            [co.fwoar.moldable.builtin :as builtin]
            [datascript.core :as d]))

(def ^:private db
  (d/db-with (d/empty-db {:object/id  {:db/unique :db.unique/identity}
                          :type/name  {:db/unique :db.unique/identity}
                          :entity/isa {:db/cardinality :db.cardinality/many}})
             [{:type/name "person"}
              {:object/id "ada" :object/title "Ada Lovelace" :object/type "person" :entity/isa ["person"] :person/born 1815}
              {:object/id "grace" :object/title "Grace Hopper" :object/type "person" :entity/isa ["person"] :person/born 1906}]))

(def ^:private schema {":person/born" {":graph/doc" "the year a person was born"}})

(def ^:private components
  (merge (builtin/components)
         {"person-born"
          (pr-str '{:doc      "the year a person was born"
                    :presents :person
                    :title    "Born"
                    :props    {:object {:type :object :required true}}
                    :sources  {:born {:query [:find ?b :in $ ?p :where [?p :person/born ?b]] :inputs [[:prop :object]]}}
                    :layout   [:stat {:source :born :label "born"}]})}))

(def ^:private people
  (pr-str '{:ui/title "People"
            :ui/sources {:born {:query [:find ?p ?b :where [?p :person/born ?b]]}}
            :ui/layout [:stack
                        [:table {:source :born}]
                        [:person-born {:object "ada"}]
                        [:person-born {:object "grace"}]]}))

(def ^:private outbox-doc (get (builtin/documents) "outbox"))

(defn- played
  "The script played by the port (test/outbox.mjs) -> {\"results\" [...] \"sent\" [...]
  \"server\" {...}}."
  [script]
  (let [inputs (java.io.File/createTempFile "outbox" ".json")]
    (try
      (spit inputs (json/write-str {"snapshot" {"db" (d/serializable db) "schema" schema}
                                    "library"  components
                                    ;; (the server holds what the copy does, to begin with)
                                    "holds"    {"ada :person/born" 1815 "grace :person/born" 1906}
                                    "script"   script}))
      (let [p   (.start (ProcessBuilder. ["node" "test/outbox.mjs" "resources/co/fwoar/moldable_native/moldable-core.js" (str inputs)]))
            out (slurp (.getInputStream p))
            err (slurp (.getErrorStream p))]
        (when-not (zero? (.waitFor p)) (throw (ex-info (str "node failed: " err) {})))
        (let [said (json/read-str out)]
          (doseq [r (get said "results")] (when (get r "threw") (throw (ex-info (get r "threw") {}))))
          said))
      (finally (.delete inputs)))))

(defn- born
  "A change of the year someone was born, as `run` hands the effect back: the object a
  presentation, the values as a view gave them."
  [who from to]
  ["change" {"object" who "type" "person"} ":person/born" from to])

(defn- ids [outbox k] (mapv #(get % "id") (get outbox k)))
(defn- dids [result] (mapv #(get % "did") (get result "log")))

(defn- cells
  "Every text a pane tree shows — a table's cells, a text's lines, a figure's value — as
  text."
  [tree]
  (let [found (volatile! [])
        leaves (fn leaves [x] (cond (map? x) nil (sequential? x) (run! leaves x) (some? x) (vswap! found conj (str x))))]
    ((fn walk [x]
       (cond (map? x)        (do (doseq [k ["rows" "text" "value"]] (leaves (get x k)))
                                 (run! walk (vals x)))
             (sequential? x) (run! walk x)))
     tree)
    @found))

(defn- unsent
  "The objects of the panes a tree marks as showing something not yet the server's."
  [tree]
  (let [found (volatile! #{})]
    ((fn walk [x]
       (cond (map? x)        (do (when (get x "unsent") (vswap! found into (map #(get % "object") (get x "presents"))))
                                 (run! walk (vals x)))
             (sequential? x) (run! walk x)))
     tree)
    @found))

(deftest an-effect-is-the-outboxs-or-not
  (let [{:strs [results sent]} (played [{"do" "run" "effect" ["navigate" "/x"] "id" "w0"}
                                        {"do" "run" "effect" ["change" {"object" ""} ":person/born" 1 2] "id" "w0"}
                                        {"do" "run" "effect" (born "ada" 1815 1816) "id" "w1"}])]
    (is (= {"effect" nil} (select-keys (nth results 0) ["effect"])) "an effect that writes nothing is the port's as before")
    (is (string? (get (nth results 1) "lacks")) "a write that cannot be made is said, not queued")
    (is (= [] (ids (get (nth results 1) "held") "queue")))
    (testing "online, a write is sent at once through the same outbox, with its id, and answered"
      (is (= ["queued" "applied"] (dids (nth results 2))))
      (is (= [{"id" "w1" "method" "POST" "path" "/api/change"
               "headers" {"Moldable-Scope" "ada" "Write-Id" "w1" "Write-Pairing" "pairing-1"}
               "body" {"attr" ":person/born" "old" 1815 "new" 1816}}]
             sent)
          "and the pairing it is sent under, by the name the server gave it")
      (is (= [] (ids (get (nth results 2) "held") "queue")))
      (is (true? (get (last (get (nth results 2) "log")) "refresh")) "the outbox empty again: the copy is brought along"))))

(deftest queued-offline-kept-killed-and-drained
  (let [{:strs [results sent server]}
        (played [{"do" "copy"}
                 {"do" "offline"}
                 {"do" "run" "effect" (born "ada" 1815 1816) "id" "w1"}
                 {"do" "run" "effect" (born "ada" 1816 1817) "id" "w2"}       ; builds on the first
                 {"do" "panes" "source" people}
                 {"do" "run" "effect" ["fact-assert" "grace" "{\"attr\":\":object/title\",\"value\":\"Amazing Grace\"}"] "id" "w3"}
                 {"do" "copy"}
                 {"do" "kill"}
                 {"do" "panes" "source" people}
                 {"do" "panes" "source" outbox-doc}
                 {"do" "online"}
                 {"do" "copy"}
                 {"do" "panes" "source" people}
                 {"do" "refreshed" "behind" true}
                 {"do" "panes" "source" people}
                 {"do" "refreshed"}
                 {"do" "panes" "source" people}])
        [copy-before _ w1 w2 shown w3 copy killed shown-after listed online copy-after applied same still fresh at-last] results]
    (testing "made while the server is away: queued, kept, and said to be waiting"
      (is (= ["queued" "again"] (dids w1)) "sent, and not answered")
      (is (= ["queued"] (dids w2)) "the second waits its turn: one at a time")
      (is (= ["w1" "w2" "w3"] (ids (get w3 "held") "queue")))
      (is (= ["w1" "w2" "w3"] (ids (get w3 "disk") "queue")) "kept as it is held")
      (is (true? (get (first (get w3 "log")) "holds")))
      (is (= {"text" "3 changes wait to be sent" "command" ["show-outbox"] "label" "Show"} (get w3 "note"))))
    (testing "the copy shows the device's own writes at once — and is itself as the server sent it"
      (is (some #{"1817"} (cells (get shown "panes"))))
      (is (not-any? #{"1815"} (cells (get shown "panes"))))
      (is (= #{"ada"} (unsent (get shown "panes"))) "what shows a queued write's object is marked; nothing else is")
      (is (= (get copy-before "copy") (get copy "copy"))
          "what the sync reads and the port keeps as the server's copy holds none of it")
      (is (= (get (json/read-str (json/write-str (d/serializable db))) "eavt") (get-in copy ["copy" "db" "eavt"]))
          "it is the facts the server sent"))
    (testing "the app killed: a new core takes the outbox up from what was kept"
      (is (= ["loaded"] (dids killed)))
      (is (= ["w1" "w2" "w3"] (ids (get killed "held") "queue")))
      (is (some #{"1817"} (cells (get shown-after "panes"))) "and shows the same")
      (testing "and the document `outbox` lists what waits"
        (let [said (cells (get listed "panes"))]
          (is (some #{"3 changes wait to be sent"} said))
          (is (some #{"change :person/born of ada"} said))
          (is (some #{"assert a fact of grace"} said)))))
    (testing "the server back: drained, the oldest first, each once"
      (is (= ["sent" "applied" "applied" "applied"] (dids online)))
      (is (= ["w1" "w1" "w2" "w3"] (mapv #(get % "id") sent)) "w1 was sent again under its own id")
      (is (= {"w1" 1 "w2" 1 "w3" 1} (get server "applied")))
      (is (= {"ada :person/born" 1817 "grace :person/born" 1906} (get server "values")))
      (is (= [{"path" "/api/facts" "body" {"assert" {"attr" ":object/title" "value" "Amazing Grace" "ref" "grace"}}}] (get server "notes")))
      (is (= [] (ids (get online "held") "queue")))
      (is (= [] (ids (get online "disk") "queue")))
      (is (nil? (get online "note")))
      (is (true? (get (last (get online "log")) "refresh"))))
    (testing "applied, it is shown still until the copy is the server's"
      (is (= (get copy "copy") (get copy-after "copy")))
      (is (some #{"1817"} (cells (get applied "panes"))))
      (is (= #{} (unsent (get applied "panes"))) "no longer marked: nothing waits")
      (is (= ["refreshed"] (dids same)))
      (is (some #{"1817"} (cells (get still "panes"))) "a server that has not built its graph since takes nothing away")
      (is (= ["refreshed"] (dids fresh)))
      (is (some #{"1815"} (cells (get at-last "panes"))) "the copy brought along, what is shown is the copy's (here: the test's, unchanged)"))))

(deftest answers-lost-and-come-twice
  (let [{:strs [results sent server]}
        (played [{"do" "lose" "answers" 2}
                 {"do" "run" "effect" (born "ada" 1815 1816) "id" "w1"}   ; applied; the answer is lost
                 {"do" "retry"}                                          ; again: answered from the record; lost too
                 {"do" "kill"}
                 {"do" "retry"}                                          ; and again, by another core
                 {"do" "again"}                                          ; the same answer arrives once more
                 {"do" "drop" "requests" 1}
                 {"do" "run" "effect" (born "ada" 1816 1817) "id" "w2"}   ; the request never arrives
                 {"do" "retry"}])
        [_ w1 retry _ after-kill twice _ w2 w2-again] results]
    (is (= ["queued" "again"] (dids w1)))
    (is (true? (get (last (get w1 "log")) "again")) "the port is told to ask again later")
    (is (= ["sent" "again"] (dids retry)))
    (is (= ["w1"] (ids (get retry "held") "queue")) "not answered: still queued")
    (is (= ["sent" "applied"] (dids after-kill)) "the server says what became of it")
    (is (= ["stale"] (dids twice)) "an answer come twice changes nothing")
    (is (= [] (ids (get twice "held") "queue")))
    (is (= ["queued" "again"] (dids w2)))
    (is (= ["sent" "applied"] (dids w2-again)))
    (is (= ["w1" "w1" "w1" "w2" "w2"] (mapv #(get % "id") sent)))
    (is (= {"w1" 1 "w2" 1} (get server "applied")) "sent three times, applied once")
    (is (= 1817 (get-in server ["values" "ada :person/born"])))
    (is (= [] (get (last results) "said")) "nothing was not made")))

(deftest a-conflict-is-a-draft-redone-or-discarded
  (let [{:strs [results sent server]}
        (played [{"do" "offline"}
                 {"do" "run" "effect" (born "ada" 1815 1816) "id" "w1"}
                 {"do" "run" "effect" (born "grace" 1906 1907) "id" "w2"}
                 {"do" "applies" "source" outbox-doc}
                 {"do" "elsewhere" "object" "ada" "attr" ":person/born" "value" 1820}
                 {"do" "online"}
                 {"do" "kill"}
                 {"do" "applies" "source" outbox-doc}
                 {"do" "panes" "source" outbox-doc}
                 {"do" "accept" "command" "send-again" "specs" [["draft" "any" "outbox-draft"]] "doc" "Send again" "source" outbox-doc "ui" "outbox"}
                 {"do" "panes" "source" people}
                 {"do" "run" "effect" ["outbox-redo" {"value" "w1"}] "id" "w3"}
                 {"do" "elsewhere" "object" "grace" "attr" ":person/born" "value" 1900}
                 {"do" "run" "effect" (born "grace" 1907 1908) "id" "w4"}
                 {"do" "run" "effect" ["outbox-discard" "=w4"] "id" "unused"}
                 {"do" "run" "effect" ["outbox-discard" "=w4"] "id" "unused"}
                 {"do" "applies" "source" outbox-doc}])
        [_ _ _ waiting _ online killed kept listed sheet shown redo _ w4 discard gone none-left] results]
    (testing "the server holds something else: taken out of the queue, kept as a draft, and said"
      (is (= ["sent" "conflict" "applied"] (dids online)) "and what follows it is sent all the same")
      (is (= ["w1"] (ids (get online "held") "drafts")))
      (is (= ["w1"] (ids (get online "disk") "drafts")) "kept")
      (is (= 1820 (get-in online ["held" "drafts" 0 "current"])))
      (is (= {"attr" ":person/born" "old" 1815 "new" 1816} (get-in online ["held" "drafts" 0 "write" "body"])) "with its content")
      (is (= ["Not made: change :person/born of ada — ada's :person/born is 1820, not 1815. It is kept as a draft."] (get online "said")))
      (is (= {"text" "1 was not made: kept as a draft" "command" ["show-outbox"] "label" "Show"} (get online "note"))))
    (testing "the app killed: the draft is there still, listed with what the server holds"
      (is (= ["w1"] (ids (get killed "held") "drafts")))
      (let [said (cells (get listed "panes"))]
        (is (some #{"Not made: conflict."} said))
        (is (some #{"The server holds 1820."} said))
        (is (some #{"ada's :person/born is 1820, not 1815"} said))))
    (testing "what is done with a draft applies while there is one, and only then"
      (is (= {} (get waiting "applies")) "changes wait, none was refused: nothing to send again or discard")
      (is (= {"send-again" true "discard" true "settle" true} (get kept "applies")))
      (is (= {} (get none-left "applies")) "the last one discarded"))
    (testing "the sheet that asks which draft offers it"
      (is (some #(= {"value" "w1" "text" "change :person/born of ada (conflict)"} %)
                (tree-seq coll? #(if (map? %) (vals %) %) (get sheet "sheet")))))
    (testing "what was not made is not shown as made"
      (is (some #{"1815"} (cells (get shown "panes"))))
      (is (not-any? #{"1816"} (cells (get shown "panes")))))
    (testing "redone: a new write, a new id, over what the server said it holds"
      (is (= ["queued" "applied"] (dids redo)))
      (is (= {"id" "w3" "method" "POST" "path" "/api/change"
              "headers" {"Moldable-Scope" "ada" "Write-Id" "w3" "Write-Pairing" "pairing-1"}
              "body" {"attr" ":person/born" "old" 1820 "new" 1816}}
             (last (filter #(= "w3" (get % "id")) sent))))
      (is (= [] (ids (get redo "held") "drafts")))
      (is (= 1816 (get-in server ["values" "ada :person/born"]))))
    (testing "discarded: gone, and nothing is sent for it"
      (is (= ["queued" "conflict"] (dids w4)))
      (is (= ["discarded"] (dids discard)))
      (is (= [] (ids (get discard "held") "drafts")))
      (is (= [] (ids (get discard "disk") "drafts")))
      (is (= ["refused"] (dids gone)) "there is no such draft any more")
      (is (= 1900 (get-in server ["values" "grace :person/born"])))
      (is (= {"w2" 1 "w3" 1} (get server "applied"))))))

(defn- nodes "Every pane of a drawing whose component is `tag`." [panes tag]
  (filter #(and (map? %) (= tag (get % "tag"))) (tree-seq coll? #(if (map? %) (vals %) %) panes)))

(deftest two-changes-of-one-text-are-shown-and-put-together
  (let [title (fn [old new] ["change" "ada" ":object/title" old new])
        {:strs [results sent server]}
        (played [{"do" "offline"}
                 {"do" "run" "effect" (title "Ada Lovelace" "Ada King Lovelace") "id" "w1"}
                 {"do" "elsewhere" "object" "ada" "attr" ":object/title" "value" "Ada Lovelace of London"}
                 {"do" "online"}
                 {"do" "kill"}
                 {"do" "panes" "source" outbox-doc}
                 {"do" "accept" "command" "settle" "supplied" {"draft" "=w1"} "specs" [["text" "any" "text"]] "doc" "Put together" "source" outbox-doc "ui" "outbox"}
                 {"do" "run" "effect" ["outbox-settle" "=w1" {"value" "Ada King Lovelace of London"}] "id" "w2"}
                 {"do" "panes" "source" outbox-doc}])
        [_ _ _ online _ shown sheet settled after] results]
    (is (= ["sent" "conflict"] (dids online)))
    (testing "the draft shows both changes, each from what both began from"
      (is (= [["Your change" ["p" {} "Ada " ["strong" {} "King "] "Lovelace"] "added “King”"]
              ["The server's change" ["p" {} "Ada Lovelace" ["strong" {} " of London"]] "added “of London”"]]
             (mapv (fn [n] [(get n "label") (get-in n ["doc" 2]) (get n "said")]) (nodes (get shown "panes") "differences"))))
      (is (some #{"Both changes fit together."} (cells (get shown "panes"))))
      (is (= [["settle" "=w1"] ["send-again" "=w1"] ["discard" "=w1"]]
             (mapv #(get-in % ["gadget" "activate"]) (nodes (get shown "panes") "button")))))
    (testing "the sheet begins with the two put together, both changes still in sight"
      (is (= "Ada King Lovelace of London" (get-in (first (nodes (get sheet "sheet") "field")) ["gadget" "value"])))
      (is (= 2 (count (nodes (get sheet "sheet") "differences"))))
      (is (= {"text" "sent/value"} (get-in sheet ["sheet" "args"]))))
    (testing "what is settled is one write, over what the server held, and is applied"
      (is (= ["queued" "applied"] (dids settled)))
      (is (= {"attr" ":object/title" "old" "Ada Lovelace of London" "new" "Ada King Lovelace of London"}
             (get (last sent) "body")))
      (is (= "Ada King Lovelace of London" (get-in server ["values" "ada :object/title"])))
      (is (= [] (ids (get settled "held") "drafts")))
      (is (empty? (nodes (get after "panes") "differences"))))))

(deftest a-refusal-is-a-draft-sent-again-under-its-own-id
  (let [{:strs [results sent server]}
        (played [{"do" "lose" "answers" 1}
                 {"do" "run" "effect" (born "ada" 1815 1816) "id" "w1"}   ; applied; the answer is lost
                 {"do" "revoke"}
                 {"do" "retry"}                                          ; refused: the pairing has ended
                 {"do" "run" "effect" ["fact-retract" "grace" ":object/title" "\"Grace Hopper\""] "id" "w2"}
                 {"do" "kill"}
                 {"do" "panes" "source" outbox-doc}
                 {"do" "pair"}
                 {"do" "run" "effect" ["outbox-redo" "=w1"] "id" "w9"}
                 {"do" "run" "effect" ["outbox-redo" "=w2"] "id" "w9"}])
        [_ w1 _ refused w2 killed listed _ redo1 redo2] results]
    (is (= ["queued" "again"] (dids w1)))
    (testing "a refusal is an answer: the write leaves the queue, and is kept"
      (is (= ["sent" "refused"] (dids refused)))
      (is (= ["w1"] (ids (get refused "held") "drafts")))
      (is (= [] (ids (get refused "held") "queue")))
      (is (= ["Not made: change :person/born of ada — this device may no longer write here. It is kept as a draft."]
             (get refused "said"))))
    (is (= ["queued" "refused"] (dids w2)))
    (is (= ["w1" "w2"] (ids (get killed "held") "drafts")) "the drafts outlive the app")
    (testing "and it is said that an earlier sending may have been applied"
      (is (some #(re-find #"An earlier sending of this may have been applied" %) (cells (get listed "panes")))))
    (testing "paired again and sent again under the id it has, the server says what it holds of it"
      (is (= ["queued" "again" "applied"] (dids redo1)) "refused for the pairing it named, told the one in force, and sent again at once")
      (is (= "w1" (get (first (get redo1 "log")) "id")) "not the new id the port offered")
      (is (= ["queued" "applied"] (dids redo2)))
      (is (= ["w1" "w1" "w2" "w1" "w1" "w2"] (mapv #(get % "id") sent)))
      (is (= {"w1" 1 "w2" 1} (get server "applied")) "the change applied before the revocation is not made twice")
      (is (= [] (ids (get redo2 "held") "drafts")))
      (is (= [] (ids (get redo2 "disk") "drafts"))))))

(defn- named [sent] (mapv #(vector (get % "id") (get-in % ["headers" "Write-Pairing"])) sent))

(deftest a-device-does-not-name-a-pairing-not-in-force-for-good
  (testing "a read's answer comes after the device was paired again: the name it carries is not heard"
    ;; (paired again and not told the name; a read made; paired once more; the name of
    ;; that pairing heard; then the read's answer, with a name the device never heard)
    (let [{:strs [results sent server]}
          (played [{"do" "revoke"} {"do" "pair" "unnamed" true}
                   {"do" "read"}
                   {"do" "revoke"} {"do" "pair" "unnamed" true}
                   {"do" "hear"}
                   {"do" "answered"}
                   {"do" "run" "effect" (born "ada" 1815 1816) "id" "w1"}])
          [_ _ _ _ _ _ late w1] results]
      (is (= ["stale"] (dids late)))
      (is (= [2 "pairing-3"] (mapv (get late "held") ["pairing" "named"])))
      (is (= ["queued" "applied"] (dids w1)))
      (is (= [["w1" "pairing-3"]] (named sent)) "sent once, naming the pairing in force")
      (is (= {"w1" 1} (get server "applied")))))
  (testing "the device took a pairing not in force for its own: the server's refusal says which is, and the write goes again"
    ;; (the pairing changed without the device's part while a read was out, whose late
    ;; answer is the first to say a name)
    (let [{:strs [results sent server]}
          (played [{"do" "revoke"} {"do" "pair" "unnamed" true}
                   {"do" "read"}
                   {"do" "modify"}
                   {"do" "answered"}
                   {"do" "run" "effect" (born "ada" 1815 1816) "id" "w1"}
                   {"do" "run" "effect" (born "grace" 1906 1907) "id" "w2"}])
          [_ _ _ _ late w1 w2] results]
      (is (= ["paired"] (dids late)) "taken for the present one: nothing says otherwise")
      (is (= "pairing-2" (get-in late ["held" "named"])))
      (is (= ["queued" "again" "applied"] (dids w1)) "refused, and not a draft: the refusal names the pairing in force")
      (is (= [] (ids (get w1 "held") "drafts")))
      (is (= "pairing-3" (get-in w1 ["held" "named"])))
      (is (= ["queued" "applied"] (dids w2)) "and from then on")
      (is (= [["w1" "pairing-2"] ["w1" "pairing-3"] ["w2" "pairing-3"]] (named sent)))
      (is (= {"w1" 1 "w2" 1} (get server "applied")))
      (is (= [] (get w2 "said")) "nothing was said to the person"))))

(deftest a-write-is-judged-by-the-pairing-it-was-sent-under
  (testing "a sending still in the network when the device is told it was refused, and paired again"
    (let [{:strs [results sent server]}
          (played [{"do" "hold" "what" "request"}
                   {"do" "run" "effect" (born "ada" 1815 1816) "id" "w1"}   ; slow: the port gives up on it
                   {"do" "revoke"}
                   {"do" "retry"}                                          ; refused: the pairing has ended
                   {"do" "pair"}
                   {"do" "arrive"}                                         ; the first sending arrives now
                   {"do" "kill"}
                   {"do" "run" "effect" ["outbox-redo" "=w1"] "id" "w9"}])
          [_ w1 _ refused paired late _ redo] results]
      (is (= ["queued" "again"] (dids w1)))
      (is (= ["sent" "refused"] (dids refused)))
      (is (= ["w1"] (ids (get refused "held") "drafts")) "told it was not made: a draft")
      (is (= ["same"] (dids paired)) "another name is taken from a refusal alone")
      (testing "it names the pairing it was sent under, which has ended: not made behind the draft"
        (is (= {} (get late "applied")))
        (is (= ["stale"] (dids late)) "and its refusal says nothing to the device")
        (is (= ["w1"] (ids (get late "held") "drafts"))))
      (testing "the draft made again: under its own id and the pairing the device has now — kept across a start"
        (is (= ["queued" "applied"] (dids redo)))
        (is (= [["w1" "pairing-1"] ["w1" "pairing-1"] ["w1" "pairing-2"]] (named sent)))
        (is (= {"w1" 1} (get server "applied")))
        (is (= 1816 (get-in server ["values" "ada :person/born"])))
        (is (= [] (ids (get redo "held") "drafts"))))))
  (testing "the device paired again while a write was on its way: the late request and the late answer"
    (let [{:strs [results sent server]}
          (played [{"do" "hold" "what" "request"}
                   {"do" "run" "effect" (born "ada" 1815 1816) "id" "w1"}   ; slow: the port gives up on it
                   {"do" "revoke"}
                   {"do" "hold" "what" "answer"}
                   {"do" "retry"}                                          ; refused, and that answer is slow too
                   {"do" "hold" "what" "request" "waited" true}
                   {"do" "pair" "unnamed" true}                            ; its name asked for, and sent again under it: on its way
                   {"do" "arrive"}                                         ; the first sending, at the server
                   {"do" "arrive"}                                         ; the second one's refusal, at the device
                   {"do" "arrive"}])                                       ; and the one on its way
          [_ w1 _ _ again _ paired late-request late-answer answered] results]
      (is (= ["queued" "again"] (dids w1)))
      (is (= ["sent" "again"] (dids again)))
      (is (= ["paired" "named"] (dids paired)))
      (is (= "w1" (get-in paired ["held" "flying"])) "sent again at once, under the pairing the device has now")
      (testing "the late request names a pairing since ended: refused, and that is no answer to this sending"
        (is (= {} (get late-request "applied")))
        (is (= ["stale"] (dids late-request)))
        (is (= "w1" (get-in late-request ["held" "flying"])) "which is waited for still"))
      (testing "the late refusal answers a sending under a pairing since ended: not taken"
        (is (= ["stale"] (dids late-answer)))
        (is (= ["w1"] (ids (get late-answer "held") "queue")))
        (is (= [] (ids (get late-answer "held") "drafts")))
        (is (= [] (get late-answer "said"))))
      (testing "the sending under this pairing is answered: made, once"
        (is (= ["applied"] (dids answered)))
        (is (= [["w1" "pairing-1"] ["w1" "pairing-1"] ["w1" "pairing-2"]] (named sent)))
        (is (= {"w1" 1} (get server "applied")))
        (is (= [] (ids (get answered "held") "queue")))
        (is (= [] (get answered "said")) "nothing was not made"))))
  (testing "the operator changed what the device may do: another pairing, and the device took no part"
    (let [{:strs [results sent server]}
          (played [{"do" "modify"}
                   {"do" "run" "effect" (born "ada" 1815 1816) "id" "w1"}])
          [_ w1] results]
      (is (= ["queued" "again" "applied"] (dids w1))
          "refused naming the pairing in force, and sent again at once under the id it has, naming that one")
      (is (= "refused under a pairing since ended" (get (second (get w1 "log")) "why")))
      (is (= [] (ids (get w1 "held") "drafts")))
      (is (= [["w1" "pairing-1"] ["w1" "pairing-2"]] (named sent)))
      (is (= {"w1" 1} (get server "applied")))
      (is (= [] (get w1 "said")))))
  (testing "paired again and not told the name: it is asked for before anything is sent"
    (let [{:strs [results sent asks server]}
          (played [{"do" "revoke"}
                   {"do" "pair" "unnamed" true}                            ; the device knows only that it was
                   {"do" "hold" "what" "request"}
                   {"do" "run" "effect" (born "ada" 1815 1816) "id" "w1"}   ; slow: the port gives up on it
                   {"do" "revoke"}
                   {"do" "retry"}                                          ; refused: the pairing has ended
                   {"do" "pair"}
                   {"do" "arrive"}])                                       ; the first sending arrives now
          [_ paired _ w1 _ refused _ late] results]
      (is (= ["paired"] (dids paired)))
      (is (nil? (get-in paired ["held" "named"])))
      (is (= ["queued" "named" "again"] (dids w1)) "the name is heard first, and the write goes under it")
      (is (= [{"method" "GET" "path" "/api/session" "under" 1}] asks) "one read, made for what its answer says of the pairing")
      (is (= [["w1" "pairing-2"] ["w1" "pairing-2"]] (named sent)) "no sending names no pairing")
      (is (= ["sent" "refused"] (dids refused)))
      (is (= ["w1"] (ids (get refused "held") "drafts")))
      (testing "so the sending that arrives after the device was paired once more is of a pairing since ended"
        (is (= {} (get late "applied")) "not made behind the draft")
        (is (= {} (get server "applied")))
        (is (= ["stale"] (dids late)))
        (is (= ["w1"] (ids (get late "held") "drafts"))))))
  (testing "revoked before it heard the new pairing's name: the ask is refused, and what is written is refused with it"
    (let [{:strs [results sent asks server]}
          (played [{"do" "revoke"}
                   {"do" "pair" "unnamed" true}
                   {"do" "revoke"}
                   {"do" "run" "effect" (born "ada" 1815 1816) "id" "w1"}
                   {"do" "run" "effect" (born "grace" 1906 1907) "id" "w2"}
                   {"do" "pair"}
                   {"do" "run" "effect" ["outbox-redo" "=w1"] "id" "w9"}])
          [_ _ _ w1 w2 _ redo] results]
      (is (= ["queued" "refused"] (dids w1)) "not left queued for good")
      (is (= ["queued" "refused"] (dids w2)))
      (is (= [] (ids (get w2 "held") "queue")))
      (is (= ["w1" "w2"] (ids (get w2 "held") "drafts")) "kept as drafts, under their ids")
      (is (= ["w1" "w2"] (ids (get w2 "disk") "drafts")))
      (is (= [false true] (mapv (last (get w2 "log")) ["holds" "refresh"])) "and the copy is held no longer")
      (is (= ["Not made: change :person/born of ada — this device may no longer write here. It is kept as a draft."
              "Not made: change :person/born of grace — this device may no longer write here. It is kept as a draft."]
             (get w2 "said")))
      (is (= [] (subvec sent 0 (dec (count sent)))) "nothing was sent of them")
      (is (= 2 (count asks)))
      (testing "paired again, one is sent again under the id it has"
        (is (= ["queued" "applied"] (dids redo)))
        (is (= [["w1" "pairing-3"]] (named sent)))
        (is (= {"w1" 1} (get server "applied")))
        (is (= ["w2"] (ids (get redo "held") "drafts")))))))
