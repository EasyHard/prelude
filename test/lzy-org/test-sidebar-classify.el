;;; test/lzy-org/test-sidebar-classify.el -*- lexical-binding: t -*-
(require 'ert)
(require 'lzy-org-sidebar-classify)

;; All days are absolute integer days (as from `time-to-days`).
(defconst t-today 739000)

(ert-deftest classify-not-active-todo ()
  (should (eq :none (lzy/sidebar-classify nil  nil nil nil t-today)))
  (should (eq :none (lzy/sidebar-classify "DONE" nil nil nil t-today))))

(ert-deftest classify-refile-wins ()
  (should (eq :refile
              (lzy/sidebar-classify "TODO" '("REFILE")
                                    (1+ t-today) (1+ t-today) t-today)))
  ;; REFILE beats HOLD too.
  (should (eq :refile
              (lzy/sidebar-classify "HOLD" '("REFILE") nil nil t-today))))

(ert-deftest classify-hold-wins-over-time ()
  (should (eq :hold
              (lzy/sidebar-classify "HOLD" nil
                                    (- t-today 3) (1+ t-today) t-today))))

(ert-deftest classify-today-beats-overdue-deadline ()
  ;; SCHEDULED today + DEADLINE in past -> :today (today rule before overdue).
  (should (eq :today
              (lzy/sidebar-classify "TODO" nil
                                    (- t-today 2) t-today t-today))))

(ert-deftest classify-overdue-deadline ()
  (should (eq :overdue-deadline
              (lzy/sidebar-classify "TODO" nil
                                    (- t-today 1) nil t-today))))

(ert-deftest classify-overdue-sched ()
  (should (eq :overdue-sched
              (lzy/sidebar-classify "TODO" nil
                                    nil (- t-today 1) t-today))))

(ert-deftest classify-todos-when-no-dates ()
  (should (eq :todos
              (lzy/sidebar-classify "TODO" nil nil nil t-today))))

(ert-deftest classify-deadline-week ()
  (should (eq :deadline-week
              (lzy/sidebar-classify "TODO" nil (+ t-today 1) nil t-today)))
  (should (eq :deadline-week
              (lzy/sidebar-classify "TODO" nil (+ t-today 7) nil t-today))))

(ert-deftest classify-deadline-month ()
  (should (eq :deadline-month
              (lzy/sidebar-classify "TODO" nil (+ t-today 8) nil t-today)))
  (should (eq :deadline-month
              (lzy/sidebar-classify "TODO" nil (+ t-today 28) nil t-today))))

(ert-deftest classify-sched-week-after-deadline-not-applicable ()
  (should (eq :sched-week
              (lzy/sidebar-classify "TODO" nil nil (+ t-today 3) t-today))))

(ert-deftest classify-sched-month ()
  (should (eq :sched-month
              (lzy/sidebar-classify "TODO" nil nil (+ t-today 20) t-today))))

(ert-deftest classify-deadline-wins-over-sched-same-window ()
  ;; DEADLINE in 3d, SCHEDULED in 2d -> :deadline-week (rule order).
  (should (eq :deadline-week
              (lzy/sidebar-classify "TODO" nil (+ t-today 3) (+ t-today 2)
                                    t-today))))

(ert-deftest classify-next-3mo-by-deadline ()
  (should (eq :next-3mo
              (lzy/sidebar-classify "TODO" nil (+ t-today 60) nil t-today))))

(ert-deftest classify-next-3mo-by-sched ()
  (should (eq :next-3mo
              (lzy/sidebar-classify "TODO" nil nil (+ t-today 60) t-today))))

(ert-deftest classify-far-future ()
  (should (eq :far-future
              (lzy/sidebar-classify "TODO" nil (+ t-today 200) nil t-today)))
  (should (eq :far-future
              (lzy/sidebar-classify "TODO" nil nil (+ t-today 200) t-today))))
