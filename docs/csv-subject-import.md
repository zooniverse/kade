---
layout: default
title: Azure-hosted subjects and CSV imports
permalink: /azure-subject-imports/
---

# Azure-hosted subjects and CSV imports

KaDE can use images already stored in Azure Blob Storage as an alternative to sourcing prediction subjects from a Panoptes subject set. A CSV associates those images with an existing context and supplies their metadata. KaDE imports the matching images as local Subjects, runs predictions on unregistered Subjects, and uploads selected images into Panoptes-managed storage. Training reuses the original Azure images.

## Subject lifecycle

1. Images exist in the context's Azure folder before import.
2. An admin submits a CSV and identifies its image filename columns. Background processing validates the CSV, checks Azure, and creates local Subjects for eligible images.
3. For a context with `prediction_source: azure_catalogue`, prediction manifests include its blob-backed Subjects that have no Panoptes ID.
4. Prediction results select Subjects using a probability threshold and a random sample. Selected images are uploaded to Panoptes-managed storage and their Subjects are added to the context's pool and active subject sets.
5. Once classification reductions are available, training catalogues use the Subjects' original Azure locations without copying the images again.

Importing a CSV does not automatically start prediction or supply training labels. Contexts using `panoptes_subject_set` retain their existing prediction source.

## Image storage

Images are matched at this location:

```text
<AZURE_UPLOADS_STORAGE_CONTAINER>/<Rails.env>/<module_name>/<extractor_name>/<filename>
```

The uploads container defaults to `uploads`. Contexts with the same module and extractor in the same environment share an image folder, while Subject records belong to individual contexts. Filenames are case-sensitive and include their extension. Only files named by the CSV are eligible for import; unrelated files and nested folders are not imported.

The storage settings have separate purposes:

| Setting | Purpose | Default container |
| --- | --- | --- |
| `AZURE_UPLOADS_STORAGE_CONTAINER` | Original imported images and retained import CSVs | `uploads` |
| `AZURE_STORAGE_PREDICTIONS_CONTAINER` | Prediction manifests | `predictions` |
| `AZURE_STORAGE_CONTAINER` | Training catalogues and existing Panoptes-image copies | `training` |

Azure access uses `AZURE_STORAGE_ACCOUNT_NAME` and `AZURE_STORAGE_ACCESS_KEY`. Prediction manifests contain image URLs without expiring access tokens, so the prediction service must be able to read those URLs. Stored CSVs can contain private metadata and require appropriate storage access controls.

Each import retains its target folder. A Subject's `blob_storage_location` stores every imported image in one ordered list, including each image's saved container path and content type. A single-image Subject uses a one-item list. For example, a two-image Subject stores:

```json
[
  { "location": "uploads/production/galaxy_zoo/rubin_dp_1/front.jpg", "content_type": "image/jpeg" },
  { "location": "uploads/production/galaxy_zoo/rubin_dp_1/back.png", "content_type": "image/png" }
]
```

Panoptes URLs are stored separately in `locations`. Changing a container setting or context configuration does not move existing files or rewrite saved locations.

## CSV metadata and validation

Each row describes one Subject with one or more images. The admin selects the columns containing image filenames; no fixed headings are required. If selected columns repeat the same filename within a row, that image is processed once. All columns are still retained as metadata. Images follow CSV column order. Filename values must be basenames, without folder paths or URLs.

```csv
Front,Back,#internal_id,category
image-a.jpg,image-a-back.png,001,galaxy
image-b.jpg,image-b-back.png,002,star
```

All columns, including the filename columns, become string metadata on the Subject. Leading zeros and `!`, `#`, and `//` heading prefixes are retained. Surrounding whitespace is trimmed, and one leading `%` is removed from a heading.

The manifest must be UTF-8 CSV with nonempty, unique headings after cleanup, consistent row lengths, and at least one data row. Identical repeated rows reuse one Subject; identical image lists with conflicting metadata invalidate the manifest.

The admin interface provides an automatic CSV preview and an image-column dropdown. The + button adds another dropdown and disappears when every header has a dropdown. A header can be selected only once. Complete validation happens in the background before any Subjects are created. Invalid manifests produce an import-level error. Correcting their contents or filename-column choices requires a new import.

## Background imports and results

A `SubjectImport` records the context, filename columns, target folder, processing status, progress, row results, and any import-level error. Its original CSV is retained as an Active Storage attachment for retries, in the uploads container under `catalogues/<Rails.env>/imports/<unique-id>.csv`.

The worker lists the expected Azure prefix, following all continuation pages and retaining properties for requested filenames. It does not download images or make an existence request for each CSV row. A storage access or listing failure fails the import rather than incorrectly reporting images as missing.

Each row has one result:

| Result | Meaning |
| --- | --- |
| Imported | All referenced images must be present and valid before one Subject is created with the CSV metadata, blob locations, and image content types. Its Panoptes ID is initially empty. |
| Already imported | An existing Subject in the same context has the same first blob location, complete image list, metadata, and content types, and is reused. |
| Missing | At least one referenced image is missing from its expected location. No Subject is created. |
| Failed | The image is empty, unsupported, has an invalid content type or incomplete Azure copy, or conflicts with an existing Subject. No new Subject is created. |

Supported extensions are JPG/JPEG, PNG, GIF, TIFF/TIF, WEBP, and BMP. A missing or generic binary content type is inferred from the extension. Import does not decode image pixels or compare image contents by checksum.

The results page retains progress, counts, row numbers, Subject links, and failure reasons. An import can complete with missing or failed rows. Retrying rechecks the retained CSV and reuses Subjects already created; it does not undo earlier successful rows. Active imports cannot be manually requeued, and concurrent workers cannot process the same import simultaneously. Each Subject's lookup and creation are protected by a context lock, preventing duplicate records for the same blob location across imports.

## Import API

The API uses KaDE's existing API basic authentication. The admin interface uses its existing authentication and CSRF protection. Both entry points share the same validation and import processing.

| Endpoint | Behavior |
| --- | --- |
| `GET /contexts/:context_id/subject_imports/configuration` | Returns the Azure account name, container, and context folder without exposing the storage key. |
| `POST /contexts/:context_id/subject_imports` | Accepts multipart `subject_import[manifest]` and `subject_import[filename_columns][]`; returns HTTP 202 with an import report and status URL. |
| `GET /contexts/:context_id/subject_imports/:id` | Returns status, counts, errors, and paginated row results. |
| `POST /contexts/:context_id/subject_imports/:id/retry` | Requeues an inactive import; rejects an already queued or running import. |

## Predictions and selection

Prediction and training continue to use the first image (the first selected CSV column). All images are retained and uploaded to Panoptes when the Subject is selected.

Azure-catalogue manifests contain each unregistered Subject's image URL, local KaDE Subject ID, project, content type, and metadata. Results must contain a valid probability for every manifest Subject, and all referenced Subjects must belong to the prediction context.

Selection follows the existing prediction flow's threshold and random-sampling rules. The job ID seeds random selection so retries use the same sample for unchanged inputs and runtime. Scores and a selected-ID list are not saved on the job.

Only one prediction job at a time can register Subjects and update subject-set memberships for a given context; other jobs for that context wait. Completed application is recorded with `applied_at`, so a repeated delivery of the same applied job does nothing. Selected Subjects belong to both the context's pool and active sets. Below-threshold Subjects not chosen for the random sample are removed from active if already registered, while their pool membership is retained. Subjects outside the prediction manifest are unchanged. Later prediction manifests exclude Subjects that already have a Panoptes ID.

## Panoptes registration and media

KaDE requires distinct active and pool subject sets on the context and verifies that both belong to its project. For each selected Subject, it downloads each Azure image in turn into a temporary file and follows the [Panoptes subject-upload protocol](https://zooniverse.github.io/panoptes/#create-a-subject): create one subject declaring all image content types, then upload each image to its corresponding signed location returned by Panoptes. A Subject is marked uploaded only after every image succeeds.

The Panoptes ID is saved on the existing local Subject before media transfer. After the upload and permanent-location lookup succeed, KaDE saves the Panoptes locations and `panoptes_upload_completed_at`. The original blob location and CSV metadata are retained. Remote metadata also includes `#kade_subject_id` for tracing.

Selected Subjects are processed in batches of at most ten. Only Subjects with completed media uploads are added to the active set. Newly registered Subjects are enrolled in the pool before being added to active. Selection never removes Subjects from the pool. The job is marked applied only after all membership updates succeed. If a later batch fails, earlier successful uploads and memberships remain.

A registration attempt is claimed atomically before creating a remote subject. An uncertain creation response blocks another creation attempt until the remote outcome is reconciled. Subjects with an existing Panoptes ID are not automatically uploaded again. If media transfer or permanent-location lookup fails after that ID was saved, manual completion is required before result processing can activate the Subject. Membership failures can be retried without repeating completed uploads.

## Training image reuse

Training requires classification reductions and a model configuration that matches their label schema. Importing images or generating predictions alone does not make them training examples.

For Subjects with imported images in `blob_storage_location`, training image synchronization skips copying. The training CSV uses the first image in that list. The training CSV uses the full original path under the Batch mount root, including its saved container, environment, folders, and filename. For example:

```text
uploads/production/galaxy_zoo/rubin_dp_1/image-a.jpg
→ /mnt/batch/tasks/fsmounts/uploads/production/galaxy_zoo/rubin_dp_1/image-a.jpg
```

The mount root defaults to `/mnt/batch/tasks/fsmounts` and can be overridden through `AZ_BATCH_NODE_MOUNTS_DIR` when generating the catalogue. The training worker must mount the image container at the corresponding location and expose it inside the training container. Training catalogues, code, and results continue to use the existing training storage configuration.

For Subjects without a saved blob location, synchronization copies all Panoptes images to Azure. The training CSV uses only the first image with the existing `TRAINING_PATH_PREFIX` behavior. A Subject with neither a blob location nor Panoptes locations cannot be exported for training.
