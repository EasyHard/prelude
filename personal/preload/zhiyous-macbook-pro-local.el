;;; zhiyous-macbook-pro-local.el --- macbook local   -*- lexical-binding: t; -*-

;; Copyright (C) 2024  Zhiyou Liu

;; Author: Zhiyou Liu <zhiyouliu@Zhiyous-MacBook-Pro.local>
;; Keywords:

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; macbook local variables

;;; Code:

;;; how to get url and calendar id for icloud calendar:
;; Step 1: Visit iCloud Web Calendar
;; Step 2: Open your browsers developer tools (How to open the developer tools in your browser)
;; Step 3: Open the “Network” tab inside the developer tools
;; Choose the “Fetch/XHR” filter
;; Step 4: Reload the iCloud Calendar webpage (a list of requests should appear in your dev tools)
;; Step 5: Search for “startup” and click on this request (Properties of this request should appear)
;; Look for “Request URL” and copy the number after the p
;; The URL should look something like this: http://pXXX-calendarws.icloud.com/ca/startup
;; Step 6: Switch to the “Payload” tab of the properties window
;; Step 7: Copy the dsid value to use later
;; Step 8: Switch to the “Preview” tab of the properties window
;; Open the Collection object using the triangle in front of it
;; Now you see a list of your calendars (title: "NAME")
;; To get the ID of one of your calendars, open the object with the title of the calendar you want to sync
;; Copy the guid value to use later
;; Step 9: “Build” your CalDAV URL
;; https://pXXX-caldav.icloud.com/dsid/calendars/guid

(defvar shared-directory "/Users/zhiyouliu/SynologyDrive")
;(defvar org-caldav-url "https://localhost/dav.php/calendars/zhiyouliu")
(defvar org-caldav-url "https://p62-caldav.icloud.com:443/1527579311/calendars")
;(setq org-caldav-calendar-id "default")
(defvar org-caldav-calendar-id "2866bc4b-71ca-423d-912a-4570f850bb03")



(provide 'zhiyous-macbook-pro-local)
;;; zhiyous-macbook-pro-local.el ends here
