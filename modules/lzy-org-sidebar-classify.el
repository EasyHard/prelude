;;; modules/lzy-org-sidebar-classify.el -*- lexical-binding: t -*-
;; Pure classifier for the ORG Todo sidebar. No org dependency.

(defconst lzy/sidebar--active-todo-kws '("TODO" "NEXT")
  "Keywords that count as an active TODO for the sidebar.
Mirrors the active part of `org-todo-keywords' set in lzy-org.el.
Update both places if the keyword set changes.")

(defconst lzy/sidebar--done-kws '("DONE" "CANCELLED")
  "Keywords representing a done/cancelled state. Always excluded from
the sidebar, even if the heading has a REFILE or AGENT tag.")

(defun lzy/sidebar-classify (kw tags dead sched today)
  "Classify a heading into a sidebar section key.

KW is the TODO keyword string (or nil). TAGS is a list of tag
strings. DEAD and SCHED are absolute integer days (as from
`time-to-days') or nil. TODAY is the absolute integer day for
today's date.

AGENT-tagged headings pass the gate even when KW isn't an active
TODO keyword, so e.g. `AGNT :AGENT:' items still get classified by
date. Done/cancelled headings are always rejected.

Returns one of :refile :hold :today :overdue-deadline :overdue-sched
:todos :deadline-week :deadline-month :sched-week :sched-month
:next-3mo :far-future :none."
  (cond
   ((member kw lzy/sidebar--done-kws) :none)
   ((not (or (member kw lzy/sidebar--active-todo-kws)
             (equal kw "HOLD")
             (member "REFILE" tags)
             (member "AGENT" tags)))
    :none)
   ((member "REFILE" tags) :refile)
   ((equal kw "HOLD") :hold)
   ((and sched (= sched today)) :today)
   ((and dead (< dead today)) :overdue-deadline)
   ((and sched (< sched today)) :overdue-sched)
   ((and (null dead) (null sched)) :todos)
   ((and dead (<= (- dead today) 7) (> (- dead today) 0)) :deadline-week)
   ((and dead (<= (- dead today) 28) (> (- dead today) 7)) :deadline-month)
   ((and sched (<= (- sched today) 7) (> (- sched today) 0)) :sched-week)
   ((and sched (<= (- sched today) 28) (> (- sched today) 7)) :sched-month)
   ((let ((d (cond ((and dead sched) (min (- dead today) (- sched today)))
                   (dead (- dead today))
                   (sched (- sched today)))))
      (and d (>= d 0) (<= d 90)))
    :next-3mo)
   ((or dead sched) :far-future)
   (t :none)))

(provide 'lzy-org-sidebar-classify)
