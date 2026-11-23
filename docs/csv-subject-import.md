# Azure-hosted subjects and CSV imports

KaDE can use images already stored in Azure Blob Storage as an alternative to sourcing prediction subjects from a Panoptes subject set. A CSV associates those images with an existing context and supplies their metadata. KaDE imports the matching images as local Subjects, runs predictions on unregistered Subjects, and uploads selected images into Panoptes-managed storage. Training reuses the original Azure images.

## Subject lifecycle

1. Images exist in the context's Azure folder before import.
2. An admin submits a CSV and identifies its filename column. Background processing validates the CSV, checks Azure, and creates local Subjects for eligible images.
3. For a context with `prediction_source: azure_catalogue`, prediction manifests include its blob-backed Subjects that have no Panoptes ID.
4. Prediction results select Subjects using a probability threshold and a random sample. Selected images are uploaded to Panoptes-managed storage and their Subjects are added to the context's active subject set.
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

Each import retains its target folder, and each Subject retains its full blob location. Changing a container setting or context configuration does not move existing files or rewrite saved locations.

## CSV metadata and validation

Each row describes one single-image Subject. The admin chooses which column contains the image filename; no fixed heading is required. Filename values must be basenames, without folder paths or URLs.

```csv
Filename,#internal_id,category
image-a.jpg,001,galaxy
image-b.jpg,002,star
```

All columns, including the filename column, become string metadata on the Subject. Leading zeros and `!`, `#`, and `//` heading prefixes are retained. Surrounding whitespace is trimmed, and one leading `%` is removed from a heading.

The manifest must be UTF-8 CSV with nonempty, unique headings after cleanup, consistent row lengths, and at least one data row. Identical repeated rows reuse one Subject; duplicate filenames with conflicting metadata invalidate the manifest.

The admin interface provides an automatic CSV preview and a filename-column selector. Complete validation happens in the background before any Subjects are created. Invalid manifests produce an import-level error. Correcting their contents or filename-column choice requires a new import.

## Background imports and results

A `SubjectImport` records the context, filename column, target folder, processing status, progress, row results, and any import-level error. Its original CSV is retained as an Active Storage attachment for retries, in the uploads container under `catalogues/<Rails.env>/imports/<unique-id>.csv`.

The worker lists the expected Azure prefix, following all continuation pages and retaining properties for requested filenames. It does not download images or make an existence request for each CSV row. A storage access or listing failure fails the import rather than incorrectly reporting images as missing.

Each row has one result:

| Result | Meaning |
| --- | --- |
| Imported | An eligible image creates a Subject containing the CSV metadata, blob location, and image content type. Its Panoptes ID is initially empty. |
| Already imported | An existing Subject in the same context has the same blob location, metadata, and content type, and is reused. |
| Missing | No image exists at the exact expected location. No Subject is created. |
| Failed | The image is empty, unsupported, has an invalid content type or incomplete Azure copy, or conflicts with an existing Subject. No new Subject is created. |

Supported extensions are JPG/JPEG, PNG, GIF, TIFF/TIF, WEBP, and BMP. A missing or generic binary content type is inferred from the extension. Import does not decode image pixels or compare image contents by checksum.

The results page retains progress, counts, row numbers, Subject links, and failure reasons. An import can complete with missing or failed rows. Retrying rechecks the retained CSV and reuses Subjects already created; it does not undo earlier successful rows. Active imports cannot be manually requeued, and concurrent workers cannot process the same import simultaneously. Only one import at a time can look up and create Subjects within a context, preventing duplicate records for the same blob location.

## Import API

The API uses KaDE's existing API basic authentication. The admin interface uses its existing authentication and CSRF protection. Both entry points share the same validation and import processing.

| Endpoint | Behavior |
| --- | --- |
| `GET /contexts/:context_id/subject_imports/configuration` | Returns the Azure account name, container, and context folder without exposing the storage key. |
| `POST /contexts/:context_id/subject_imports` | Accepts multipart `subject_import[manifest]` and `subject_import[filename_column]`; returns HTTP 202 with an import report and status URL. |
| `GET /contexts/:context_id/subject_imports/:id` | Returns status, counts, errors, and paginated row results. |
| `POST /contexts/:context_id/subject_imports/:id/retry` | Requeues an inactive import; rejects an already queued or running import. |

## Predictions and selection

Azure-catalogue manifests contain each unregistered Subject's image URL, local KaDE Subject ID, project, content type, and metadata. Results must contain a valid probability for every manifest Subject, and all referenced Subjects must belong to the prediction context.

Selection follows the existing prediction flow's threshold and random-sampling rules. The job ID seeds random selection so retries use the same sample for unchanged inputs and runtime. Scores and a selected-ID list are not saved on the job.

Only one prediction job at a time can register Subjects and update the active set for a given context; other jobs for that context wait. Completed application is recorded with `applied_at`, so a repeated delivery of the same applied job does nothing. Runs add selected Subjects without removing existing active-set members. Later prediction manifests exclude Subjects that already have a Panoptes ID.

## Panoptes registration and media

KaDE verifies that the active subject set belongs to the context's project. For each selected Subject, it downloads the Azure image into a temporary file and follows the [Panoptes subject-upload protocol](https://zooniverse.github.io/panoptes/#create-a-subject): create a subject declaring its media content type, then upload the image bytes to the signed location returned by Panoptes.

The Panoptes ID is saved on the existing local Subject before media transfer. After the upload and permanent-location lookup succeed, KaDE saves the Panoptes locations and `panoptes_upload_completed_at`. The original blob location and CSV metadata are retained. Remote metadata also includes `#kade_subject_id` for tracing.

Selected Subjects are processed in batches of at most ten. Only Subjects with completed media uploads are added to the active set. If a later batch fails, earlier successful uploads and memberships remain.

A registration attempt is claimed atomically before creating a remote subject. An uncertain creation response blocks another creation attempt until the remote outcome is reconciled. Subjects with an existing Panoptes ID are not automatically uploaded again. If media transfer or permanent-location lookup fails after that ID was saved, manual completion is required before result processing can activate the Subject. Membership failures can be retried without repeating completed uploads.

## Training image reuse

Training requires classification reductions and a model configuration that matches their label schema. Importing images or generating predictions alone does not make them training examples.

For Subjects with `blob_storage_location`, training image synchronization skips copying the image. The training CSV uses the full original path under the Batch mount root, including its saved container, environment, folders, and filename. For example:

```text
uploads/production/galaxy_zoo/rubin_dp_1/image-a.jpg
→ /mnt/batch/tasks/fsmounts/uploads/production/galaxy_zoo/rubin_dp_1/image-a.jpg
```

The mount root defaults to `/mnt/batch/tasks/fsmounts` and can be overridden through `AZ_BATCH_NODE_MOUNTS_DIR` when generating the catalogue. The training worker must mount the image container at the corresponding location and expose it inside the training container. Training catalogues, code, and results continue to use the existing training storage configuration.

Subjects without a saved blob location retain the existing first-Panoptes-image copy and `TRAINING_PATH_PREFIX` behavior. A Subject with neither a blob location nor Panoptes locations cannot be exported for training.
