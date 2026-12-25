# Phase 6 Manual E2E Testing Guide

## Environment Setup

### ✅ Prerequisites Verified

- Backend: Running on <http://localhost:8000> ✓
- Frontend: Running on <http://localhost:5174> ✓
- Branch: `feature/phase-6-search-and-image-upload`

### Test User Account

You'll need a test account with forum posting permissions:

- If you don't have one, create via Django admin: <http://localhost:8000/admin/>
- Or use existing credentials

---

## Test Suite 1: Search Functionality

### 1.1 Basic Search

**URL**: <http://localhost:5174/forum/search>

**Steps**:

1. Navigate to search page
2. Verify initial state shows "Enter a search query to begin"
3. Type "plant" in search box
4. Wait 500ms (debounce delay)
5. Verify loading spinner appears
6. Verify search results load

**Expected Results**:

- ✓ Search input is visible and focused
- ✓ Debounce prevents immediate search
- ✓ Loading spinner displays during search
- ✓ Results show matching threads and posts
- ✓ Result count displays (e.g., "Found 5 threads and 12 posts for 'plant'")

**Pass/Fail**: **\*\***\_**\*\***

---

### 1.2 Empty Search Results

**Steps**:

1. Search for "xyz123nonexistent"
2. Wait for results

**Expected Results**:

- ✓ "No results found" message displays
- ✓ Suggestion text: "Try different keywords or remove some filters"
- ✓ No error messages in console

**Pass/Fail**: **\*\***\_**\*\***

---

### 1.3 Category Filter

**Steps**:

1. Search for "watering"
2. Select a category from dropdown (e.g., "Plant Care")
3. Verify results filter to selected category

**Expected Results**:

- ✓ Category dropdown populated with forum categories
- ✓ Results update when category selected
- ✓ "Clear filters" button appears
- ✓ URL updates with `?q=watering&category=plant-care`

**Pass/Fail**: **\*\***\_**\*\***

---

### 1.4 Author Filter

**Steps**:

1. Search for "watering"
2. Type a username in "Author" field
3. Wait 500ms (debounce)
4. Verify results filter to posts by that author

**Expected Results**:

- ✓ Author filter debounces properly
- ✓ Results update after debounce
- ✓ "Clear filters" button appears
- ✓ URL updates with `?q=watering&author=username`

**Pass/Fail**: **\*\***\_**\*\***

---

### 1.5 Clear Filters

**Steps**:

1. Apply both category and author filters
2. Click "Clear filters" button
3. Verify filters reset

**Expected Results**:

- ✓ Category dropdown resets to "All Categories"
- ✓ Author input clears
- ✓ Results show unfiltered search
- ✓ "Clear filters" button disappears
- ✓ URL resets to `?q=watering`

**Pass/Fail**: **\*\***\_**\*\***

---

### 1.6 Pagination

**Steps**:

1. Search for a common term that returns many results
2. Verify pagination controls appear
3. Click "Next" button
4. Click "Previous" button

**Expected Results**:

- ✓ Pagination displays "Page 1", "Previous", "Next"
- ✓ "Previous" disabled on page 1
- ✓ "Next" disabled on last page
- ✓ Page number updates in UI
- ✓ URL updates with `?q=term&page=2`
- ✓ Results load for correct page

**Pass/Fail**: **\*\***\_**\*\***

---

### 1.7 Search Input Debouncing

**Steps**:

1. Type "w" (wait)
2. Type "a" (wait)
3. Type "t" (wait)
4. Type "er" quickly
5. Observe network tab

**Expected Results**:

- ✓ Only ONE API call made after final keystroke
- ✓ 500ms delay before search executes
- ✓ Previous searches cancelled

**Pass/Fail**: **\*\***\_**\*\***

---

### 1.8 Direct URL Navigation

**Steps**:

1. Navigate directly to: `http://localhost:5174/forum/search?q=watering&category=plant-care&page=2`
2. Verify state loads from URL params

**Expected Results**:

- ✓ Search input populated with "watering"
- ✓ Category dropdown shows "plant-care"
- ✓ Page 2 results displayed
- ✓ All filters applied correctly

**Pass/Fail**: **\*\***\_**\*\***

---

### 1.9 Error Handling

**Steps**:

1. Stop the backend server temporarily
2. Attempt a search
3. Restart backend

**Expected Results**:

- ✓ Error message displays clearly
- ✓ No JavaScript errors in console
- ✓ UI remains functional
- ✓ Can retry search after backend restarts

**Pass/Fail**: **\*\***\_**\*\***

---

### 1.10 Accessibility

**Steps**:

1. Navigate using keyboard only (Tab, Enter, arrows)
2. Use screen reader (if available)
3. Check ARIA labels

**Expected Results**:

- ✓ Search input has `aria-label="Search query"`
- ✓ Category dropdown has proper label
- ✓ Author input has proper label
- ✓ Pagination buttons keyboard accessible
- ✓ Focus visible on all interactive elements
- ✓ Semantic HTML structure (h1, nav, main)

**Pass/Fail**: **\*\***\_**\*\***

---

## Test Suite 2: Image Upload Functionality

### 2.1 Upload Area Initial State

**Steps**:

1. Navigate to a forum thread
2. Find a post with edit/upload capability
3. Locate ImageUploadWidget

**Expected Results**:

- ✓ Upload area displays with dashed border
- ✓ "Click to upload or drag and drop" text visible
- ✓ "PNG, JPG, GIF, WEBP up to 10MB (0/6 images)" displays
- ✓ Upload icon (SVG) visible

**Pass/Fail**: **\*\***\_**\*\***

---

### 2.2 Click to Upload (Valid File)

**Steps**:

1. Click upload area
2. Select a valid image (PNG, JPG, GIF, or WEBP under 10MB)
3. Wait for upload

**Expected Results**:

- ✓ File input dialog opens
- ✓ "Uploading..." spinner displays
- ✓ Image uploads successfully
- ✓ Thumbnail appears in grid
- ✓ Counter updates to "1/6 images"
- ✓ Console shows `[IMAGE_UPLOAD] Upload successful`

**Pass/Fail**: **\*\***\_**\*\***

---

### 2.3 File Type Validation

**Steps**:

1. Attempt to upload a PDF file
2. Observe error message

**Expected Results**:

- ✓ Error message: "Invalid file type. Allowed: image/jpeg, image/jpg, image/png, image/gif, image/webp"
- ✓ File not uploaded
- ✓ API call NOT made (check network tab)
- ✓ Error displayed in red alert box

**Pass/Fail**: **\*\***\_**\*\***

---

### 2.4 File Size Validation

**Steps**:

1. Attempt to upload image larger than 10MB
2. Observe error message

**Expected Results**:

- ✓ Error message: "File too large. Maximum size: 10MB"
- ✓ File not uploaded
- ✓ API call NOT made
- ✓ Error displayed in red alert box

**Pass/Fail**: **\*\***\_**\*\***

---

### 2.5 Maximum Images Limit

**Steps**:

1. Upload 6 valid images
2. Verify counter shows "6/6 images"
3. Attempt to upload 7th image

**Expected Results**:

- ✓ File input disabled when 6 images reached
- ✓ Upload area shows "opacity-50 cursor-not-allowed"
- ✓ Error message: "Maximum 6 images allowed"
- ✓ 7th image not uploaded

**Pass/Fail**: **\*\***\_**\*\***

---

### 2.6 Drag and Drop Upload

**Steps**:

1. Drag a valid image file over upload area
2. Observe hover state
3. Drop the file
4. Wait for upload

**Expected Results**:

- ✓ Border changes to green (`border-green-500`) on dragover
- ✓ Background changes to light green (`bg-green-50`)
- ✓ Hover state removes on dragleave
- ✓ File uploads on drop
- ✓ Upload completes successfully

**Pass/Fail**: **\*\***\_**\*\***

---

### 2.7 Delete Image

**Steps**:

1. Upload an image
2. Hover over thumbnail
3. Click "Delete" button
4. Wait for deletion

**Expected Results**:

- ✓ Hover shows dark overlay with delete button
- ✓ Delete button visible: `opacity-0 group-hover:opacity-100`
- ✓ Clicking delete removes image
- ✓ Counter decrements (e.g., "2/6" → "1/6")
- ✓ Thumbnail removed from grid
- ✓ Console shows `[IMAGE_UPLOAD] Delete successful`

**Pass/Fail**: **\*\***\_**\*\***

---

### 2.8 Delete Error Handling

**Steps**:

1. Stop backend server temporarily
2. Attempt to delete an image
3. Observe error

**Expected Results**:

- ✓ Error message displays: "Delete failed"
- ✓ Image remains in grid
- ✓ Counter unchanged
- ✓ Console shows `[IMAGE_UPLOAD] Delete failed`

**Pass/Fail**: **\*\***\_**\*\***

---

### 2.9 Multiple Uploads

**Steps**:

1. Upload 3 images consecutively
2. Verify all thumbnails display
3. Delete middle image
4. Upload a new image

**Expected Results**:

- ✓ All 3 thumbnails render correctly
- ✓ Grid layout responsive (2 columns mobile, 3 desktop)
- ✓ Deleting middle image doesn't affect others
- ✓ Can upload after deletion
- ✓ Counter accurate throughout

**Pass/Fail**: **\*\***\_**\*\***

---

### 2.10 Upload Progress Indication

**Steps**:

1. Upload a larger file (5-10MB)
2. Observe UI during upload

**Expected Results**:

- ✓ Upload area shows "Uploading..." text
- ✓ Animated spinner displays
- ✓ Upload area disabled during upload
- ✓ File input disabled
- ✓ Progress completes, thumbnail appears

**Pass/Fail**: **\*\***\_**\*\***

---

### 2.11 Image Preview Quality

**Steps**:

1. Upload several different image types (PNG, JPG, GIF, WEBP)
2. Verify thumbnails render correctly

**Expected Results**:

- ✓ Thumbnails display at correct size (h-32)
- ✓ `object-cover` maintains aspect ratio
- ✓ Images not distorted
- ✓ Thumbnails load quickly
- ✓ Uses `image_thumbnail` URL if available

**Pass/Fail**: **\*\***\_**\*\***

---

### 2.12 Accessibility - Image Upload

**Steps**:

1. Navigate with keyboard only
2. Tab to upload area
3. Press Enter or Space to open file dialog
4. Tab to delete button
5. Press Enter to delete

**Expected Results**:

- ✓ Upload area focusable (`tabIndex={0}`)
- ✓ `aria-label="Upload image"` present
- ✓ File input has `aria-label="File input"`
- ✓ Delete button has `aria-label="Delete image"`
- ✓ Keyboard navigation works smoothly
- ✓ Focus visible on all elements

**Pass/Fail**: **\*\***\_**\*\***

---

## Test Suite 3: Integration Tests

### 3.1 Search → Navigate to Thread → Upload Image

**Steps**:

1. Search for a thread
2. Click on a thread from results
3. Navigate to thread detail page
4. Find a post with upload capability
5. Upload an image

**Expected Results**:

- ✓ Search results clickable
- ✓ Thread detail loads correctly
- ✓ ImageUploadWidget renders
- ✓ Upload completes successfully
- ✓ Image persists on page refresh

**Pass/Fail**: **\*\***\_**\*\***

---

### 3.2 Network Error Recovery

**Steps**:

1. Open DevTools Network tab
2. Set network throttling to "Slow 3G"
3. Perform search
4. Upload image
5. Restore normal network

**Expected Results**:

- ✓ Search handles slow network gracefully
- ✓ Loading states visible
- ✓ Upload shows progress indicator
- ✓ Operations complete successfully
- ✓ No timeout errors

**Pass/Fail**: **\*\***\_**\*\***

---

### 3.3 Console Cleanliness

**Steps**:

1. Open DevTools Console
2. Perform all operations above
3. Monitor for errors/warnings

**Expected Results**:

- ✓ No JavaScript errors
- ✓ No React warnings
- ✓ Only expected logs: `[IMAGE_UPLOAD]`, `[CACHE]`, etc.
- ✓ No memory leaks (check Profiler)

**Pass/Fail**: **\*\***\_**\*\***

---

### 3.4 Responsive Design

**Steps**:

1. Test on desktop (1920x1080)
2. Test on tablet (768x1024)
3. Test on mobile (375x667)

**Expected Results**:

- ✓ Search layout adapts to screen size
- ✓ Image grid responsive (2 cols mobile, 3 desktop)
- ✓ Touch targets adequate on mobile (44x44px min)
- ✓ No horizontal scroll
- ✓ Text readable at all sizes

**Pass/Fail**: **\*\***\_**\*\***

---

## Test Suite 4: Live Link Preview

### 4.1 Public URL in Composer

**Setup**: Sign in and open a new thread, reply, or post-edit composer.

**Steps**:

1. Paste a public page URL such as a Facebook post or article URL into the editor.
2. Wait briefly for the preview request to finish.
3. Add explanatory text before or after the URL.

**Expected**:

- A Facebook-style card appears with the page image when available, source, title, description, and domain.
- The card links to the original URL and opens in a new tab.
- The card remains visible when the URL is included alongside explanatory text.
- A failed or unavailable preview does not prevent the post from being submitted.

**Pass/Fail**: **\*\***_**\*\***

---

## Summary

### Overall Test Results

- Search Functionality: \_\_\_ / 10 passed
- Image Upload: \_\_\_ / 12 passed
- Integration Tests: \_\_\_ / 4 passed
- Live Link Preview: \_\_\_ / 1 passed

**Total**: **\_ / 27 passed (**%)

<!-- markdownlint-disable MD035 -->
<!-- The numbered blanks below are fill-in-the-blank placeholders for a
     manual tester, not horizontal rules. Pre-dates todo 357. -->

### Critical Issues Found

1. ***
2. ***
3. ***

### Minor Issues Found

1. ***
2. ***
3. ***

### Notes

---

---

---

### Sign-Off

- Tester: **\*\***\_**\*\***
- Date: **\*\***\_**\*\***
- Branch: feature/phase-6-search-and-image-upload
- Commit: 82954a2

---

<!-- markdownlint-enable MD035 -->

## Automated Test Coverage Verification

Run these commands to verify automated tests still pass:

```bash
cd web

# SearchPage tests
npm test -- src/pages/forum/SearchPage.test.jsx --run

# ImageUploadWidget tests
npm test -- src/components/forum/ImageUploadWidget.test.jsx --run

# All forum tests
npm test -- src/pages/forum/ src/components/forum/ --run
```

**Expected**: All tests passing (47/47)

---

## Test Suite 4: Forum Composer Inline Image Upload (todo 357)

Distinct from Suite 2, which covers the plant-ID upload grid. This is the
**forum composer**'s inline image path: the toolbar's Insert image control in
`TipTapEditor`, uploading into the Wagtail "Forum Images" collection and
embedding an `image` body block in the post.

Automated as `e2e/forum-image-upload.spec.js`, which runs under the
`*-authenticated` projects only (the endpoint is `IsAuthenticated` + CSRF).

```bash
cd web
# Direct binary, not `npm run test:e2e` — RTK mangles Playwright's filter args
# and the run reports "No tests found".
./node_modules/.bin/playwright test e2e/forum-image-upload.spec.js \
  --project=chromium-authenticated
```

Prerequisites (local): `cd backend && python manage.py create_test_user &&
python manage.py seed_default_forum`.

The My Plants golden path, `e2e/my-plants.spec.ts`, does NOT run under
`*-authenticated`, and neither does `e2e/events.spec.ts` (Suite 5). It runs in
its own `chromium-my-plants` project. Its beforeAll reseeds the e2e user with `seed_my_plants_demo --reset`
(removes all of that user's plants), so its setup project
`setup-chromium-my-plants` depends on both `*-authenticated` projects and
starts only after they finish; it logs in again and writes its own state file,
since `auth.spec.js`'s logout has blacklisted the earlier token by then.
Selecting it runs both authenticated projects first (Firefox included):

```bash
./node_modules/.bin/playwright test --project=chromium-my-plants
```

### 4.1 Upload a chosen image

**Steps**:

1. Sign in, go to `/forum/new-thread`
2. Click **Insert image**, choose a real JPEG/PNG/GIF/WebP under 10 MB
3. Type alt text in the prompt, click **Add image**

**Expected Results**:

- ✓ The alt prompt opens _before_ the upload (the value rides the request)
- ✓ Exactly **one** POST to `/api/v1/forum/images/`, `multipart/form-data`
- ✓ The request carries an `Idempotency-Key` header
- ✓ Response 201; the inserted `<img>` has `data-image-id` = the returned id
- ✓ The `<img>`'s `alt` is the text that was typed
- ✓ Text typed before the upload is still in the draft

**Pass/Fail**: **\*\***\_**\*\***

### 4.2 Client-side rejection, then recovery

**Steps**:

1. Choose a non-image (e.g. a PDF)
2. Then choose a valid image

**Expected Results**:

- ✓ "Unsupported image type" announced; **no** network request is made
- ✓ No alt prompt for the rejected file
- ✓ Selecting again afterwards works (the input's value is cleared each time,
  so re-picking the _same_ file is not a silent no-op)

**Pass/Fail**: **\*\***\_**\*\***

### 4.3 Skip = decorative, and alt is editable afterwards

**Steps**:

1. Choose a valid image, click **Skip**
2. Select the inserted image, click **Edit image alt text**, type alt, save

**Expected Results**:

- ✓ Skip stores `alt=""` **and** `data-decorative="true"` — `alt=""` is the
  correct markup for a decorative image, not a missing alt
- ✓ Re-authoring alt updates the node with **no second upload**
- ✓ Still exactly one POST for the whole flow

**Pass/Fail**: **\*\***\_**\*\***

### 4.4 Accessible name and mobile width

**Steps**:

1. Narrow the viewport to 390 px
2. Focus and activate the Insert image control by keyboard

**Expected Results**:

- ✓ The control is reachable by its accessible name "Insert image"
  (`title` alone would not supply one — the button's only child is an
  `aria-hidden` icon, so `ToolbarButton` mirrors `title` into `aria-label`)
- ✓ The toolbar scrolls rather than clipping the control
- ✓ Activating it opens the file picker

**Pass/Fail**: **\*\***\_**\*\***

---

## Test Suite 5: Events

Finding an event and replying, and hosting one. Automated as
`e2e/events.spec.ts`, in its own `chromium-events` project, which runs after
`chromium-my-plants` with its own login. Its beforeAll runs
`seed_events_demo --reset --premium`: that removes every event the e2e user
hosts, and makes the user premium, which publishing needs.

```bash
cd web
./node_modules/.bin/playwright test --project=chromium-events
```

This runs the projects it depends on first, and is skipped when one of them
fails. To run it alone, log in first:

```bash
./node_modules/.bin/playwright test --no-deps --project=setup-chromium-events
./node_modules/.bin/playwright test --no-deps --project=chromium-events
```

Each run puts something back on twice, and a member may do that 10 times an hour.
The setup project resets that limit, so repeating the second command alone fails
at the sixth run within the hour. Then run the first one again.

To run beside servers on the usual ports, against another database, see
`E2E_WEB_PORT` in `e2e/config.js`.

Prerequisites (local): `cd backend && python manage.py create_test_user`.

### 5.1 Host an event

**Steps**:

1. On `/events`, narrow the list to **Hosting**, then to **Farmers market**
2. Open an event beside the list, click **Attending**, close it, reload
3. Create a weekly event with a photo and publish it
4. Give its second date another time and a note, cancel that date, put it back on
5. Cancel the whole event, edit its description, put it back on, reload

**Expected Results**:

- ✓ Only the events of the category show, and the filters are in the URL
- ✓ The reply shows in the panel and on the card, and is still there after the reload
- ✓ The new event shows its photo and each of its dates
- ✓ Cancelling one date leaves the others on, and it comes back with its own time
- ✓ A cancelled event can still be edited, and comes back with all of its dates
- ✓ No console error

**Pass/Fail**: **\*\***\_**\*\***

### 5.2 Reply on a phone

**Steps**:

1. At 375 px wide, open an event from the list
2. Click **Attending**, then the browser's Back

**Expected Results**:

- ✓ The event opens as a page, not a panel
- ✓ Back returns to the same card, focused and in view, with the new count

**Pass/Fail**: **\*\***\_**\*\***
