(ns co.fwoar.moldable-native.writes-test
  "What a port is told of a write (loop/write-effect, loop/outbox-step, loop/mark-pending):
  which effects are the outbox's and as what request, what a step of the outbox asks of
  the port, and which panes show something not yet the server's. The outbox itself is
  co.fwoar.moldable.outbox's tests'; the port's part, played against the core as built,
  is outbox-test's."
  (:require [clojure.test :refer [deftest is testing]]
            [co.fwoar.moldable-native.loop :as loop]))

(deftest an-effects-arguments-are-read-as-the-browser-reads-them
  (testing "a presentation its object, a value its text, a literal without its mark, nothing as nothing"
    (is (= {"attr" ":task/status" "old" nil "new" "doing" "with" {":task/by" "me"}}
           (get-in (loop/write-effect ["change" {"object" "task:1" "type" "task"} "=:task/status" nil {"value" "doing"}
                                       ":task/by" {"object" "me" "value" true}])
                   ["step" "write" "body"])))
    (is (= {"Moldable-Scope" "task:1"}
           (get-in (loop/write-effect ["change" {"object" "task:1"} ":task/status" "a" "b"]) ["step" "write" "headers"]))))
  (testing "a number stays a number: what the object holds is compared as it is held"
    (is (= 1815 (get-in (loop/write-effect ["change" "ada" ":person/born" 1815 1816]) ["step" "write" "body" "old"]))))
  (is (= {"op" "write"} (select-keys (get (loop/write-effect ["schema-remove" "=:a/b"]) "step") ["op"])))
  (is (= {"remove" ":a/b"} (get-in (loop/write-effect ["schema-remove" "=:a/b"]) ["step" "write" "body"])))
  (testing "a draft sent again or let go of"
    (is (= {"step" {"op" "redo" "draft" "w1"}} (loop/write-effect ["outbox-redo" {"value" "w1"}])))
    (is (= {"step" {"op" "discard" "draft" "w1"}} (loop/write-effect ["outbox-discard" "=w1"]))))
  (testing "what cannot be made is said; what is not a write is the port's as before"
    (is (= ["lacks"] (keys (loop/write-effect ["change" "" ":a/b" 1 2]))))
    (is (nil? (loop/write-effect ["navigate" "/x"])))
    (is (nil? (loop/write-effect ["show-ui" "outbox"])))))

(deftest what-a-step-asks-of-the-port
  (let [write (get-in (loop/write-effect ["change" "ada" ":person/born" 1815 1816]) ["step" "write"])
        ;; (the device has heard its pairing's name: any answer of the server's says it)
        named (get (loop/outbox-step nil {"op" "paired" "name" "n-one"}) "state")
        made  (loop/outbox-step named {"op" "write" "id" "w1" "write" write})]
    (is (= "/api/change" (get-in made ["send" "path"])) "the request's path: no port builds one")
    (is (= {"Moldable-Scope" "ada" "Write-Id" "w1" "Write-Pairing" "n-one"} (get-in made ["send" "headers"])))
    (testing "a device that cannot name its pairing is told what to ask first, and sends nothing"
      (let [asks (loop/outbox-step nil {"op" "write" "id" "w1" "write" write})]
        (is (= [nil {"method" "GET" "route" "session" "path" "/api/session" "under" 0}] (mapv asks ["send" "ask"])))
        (is (true? (get asks "holds")))
        (testing "the answer's name is handed back: the write goes under it"
          (let [out (loop/outbox-step (get asks "state") {"op" "asked" "under" 0 "status" 200 "pairing" "n-one"})]
            (is (= {"Moldable-Scope" "ada" "Write-Id" "w1" "Write-Pairing" "n-one"} (get-in out ["send" "headers"])))
            (is (nil? (get out "ask")))))
        (testing "no answer: the port asks again in its own time, as for a write"
          (let [out (loop/outbox-step (get asks "state") {"op" "asked" "under" 0 "error" "offline"})]
            (is (true? (get out "again")))
            (is (= "/api/session" (get-in (loop/outbox-step (get out "state") {"op" "send"}) ["ask" "path"])))))))
    (is (contains? made "keep"))
    (is (true? (get made "holds")))
    (is (nil? (get made "refresh")))
    (is (= {"text" "1 change waits to be sent" "command" ["show-outbox"] "label" "Show"} (get made "note")))
    (testing "not answered: the port asks again in its own time"
      (let [out (loop/outbox-step (get made "state") {"op" "answer" "id" "w1" "error" "offline"})]
        (is (true? (get out "again")))
        (is (true? (get out "holds")))
        (is (nil? (get out "tell")))))
    (testing "answered, and nothing left: the copy is brought along"
      (let [out (loop/outbox-step (get made "state") {"op" "answer" "id" "w1" "status" 200 "outcome" "applied"})]
        (is (true? (get out "refresh")))
        (is (false? (get out "holds")))
        (is (nil? (get out "note")))))
    (testing "not taken: said to the person at once, and noted for as long as it is kept"
      (let [out (loop/outbox-step (get made "state") {"op" "answer" "id" "w1" "status" 409 "outcome" "conflict"
                                                      "body" {"current" 1820}})]
        (is (= "Not made: change :person/born of ada — the server holds something else. It is kept as a draft." (get out "tell")))
        (is (= "1 was not made: kept as a draft" (get-in out ["note" "text"])))
        (is (true? (get out "refresh")) "what the server holds now is worth having")))
    (testing "more is queued: the copy waits"
      (let [[two] [(loop/outbox-step (get made "state") {"op" "write" "id" "w2" "write" write})]
            out   (loop/outbox-step (get two "state") {"op" "answer" "id" "w1" "status" 200 "outcome" "applied"})]
        (is (nil? (get out "refresh")))
        (is (= "w2" (get-in out ["send" "id"])))))))

(deftest what-shows-a-queued-writes-object-is-marked
  (let [tree   {"root" {"tag" "stack"
                        "children" [{"tag" "stat" "presents" [{"object" "ada" "type" "person"}]}
                                    {"tag" "stat" "presents" [{"object" "grace" "type" "person"}]
                                     "views" [{"pane" {"tag" "text" "presents" [{"object" "ada"}]}}]}
                                    {"tag" "stat" "presents" [{"object" "ada" "type" "year" "value" true}]}]}}
        outbox {"queue" [{"id" "w1" "about" "ada"} {"id" "w2"}] "drafts" [{"id" "w0" "write" {"about" "grace"}}]}
        marked (loop/mark-pending tree outbox)]
    (is (true? (get-in marked ["root" "children" 0 "unsent"])))
    (is (nil? (get-in marked ["root" "children" 1 "unsent"])) "a draft is not on its way")
    (is (true? (get-in marked ["root" "children" 1 "views" 0 "pane" "unsent"])) "wherever it is shown")
    (is (nil? (get-in marked ["root" "children" 2 "unsent"])) "a plain value that reads the same is no object")
    (is (identical? tree (loop/mark-pending tree {"queue" []})) "nothing queued: the tree as it is")))
