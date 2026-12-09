terraform {
  required_version = ">= 1.3"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 4.63.1"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.1.2"
    }
    time = {
      source  = "hashicorp/time"
      version = ">= 0.14"
    }
  }
}

locals {
  file_extensions = {
    AVRO                   = "avro",
    CSV                    = "csv",
    NEWLINE_DELIMITED_JSON = "jsonl",
    PARQUET                = "parquet",
  }
  file_extension        = local.file_extensions[var.external_data_source_format]
  google_region_jakarta = "asia-southeast2"
  table_name            = "${local.file_extension}_big_lake_table"
}

resource "random_id" "random_id" {
  byte_length = 4
}

// create a google service account to become dataset owner
resource "google_service_account" "owner" {
  account_id   = "datasetowner${random_id.random_id.hex}"
  display_name = "dataset_owner"
}

// creating the BigQuery dataset at Jakarta
module "bigquery_dataset" {
  source = "../../modules/gcp_bigquery_dataset"

  // name of the dataset, this will have run number as suffix but the friendly name will be exactly what we set
  name = "dataset_${random_id.random_id.hex}"
  // description describe the dataset
  description = "dataset's description"
  // location of the resource which here is Jakarta
  location = "asia-southeast2"
  // email of the owner of the account, can be either user or service account
  owner_email = google_service_account.owner.email
  // indicate the Google project that this resource will be created in
  google_project = var.google_project
}

module "big_lake_connection" {
  source        = "../../modules/gcp_bigquery_big_lake_connection"
  connection_id = "big_lake_connection_${random_id.random_id.hex}"
  location      = local.google_region_jakarta
}

resource "time_sleep" "wait_for_big_lake_connection_service_account" {
  depends_on = [module.big_lake_connection]

  create_duration = "30s"
}

module "big_lake_table" {
  #checkov:skip=CKV_GCP_121:Deletion protection is not needed for test resources.
  source = "../../modules/gcp_bigquery_big_lake_table"

  // Let the table detect schema automatically
  autodetect = var.external_data_source_format == "CSV" ? false : true
  // Connection id to Big Lake table
  connection_id = module.big_lake_connection.id
  // dataset id that this table will be created in
  dataset_id = module.bigquery_dataset.id
  // protect terraform from deleting the resource, set to false in this example because the test will need to be able to destroy it
  deletion_protection = false
  // description of the table
  description = "table descriptions"

  hive_partitioning_mode = "CUSTOM"
  hive_source_uri_prefix = "gs://${google_storage_bucket.big_lake_data_source.name}/{year:INTEGER}/{month:INTEGER}/{day:INTEGER}/"
  // name of this table, the table name will be name with run number, but the friendly name will be the same with what we set here
  name = local.table_name

  schema = var.external_data_source_format == "CSV" ? jsonencode([
    { name : "column1", type : "STRING", mode : "NULLABLE" },
    { name : "column2", type : "STRING", mode : "NULLABLE" },
  ]) : null
  // Format of source AVRO, CSV, NEWLINE_DELIMITED_JSON, PARQUET
  source_format = var.external_data_source_format
  // source uri that let Big Lake table read the external data from GCS
  source_uris = ["gs://${google_storage_bucket.big_lake_data_source.name}/*.${local.file_extension}"]
  csv_options = var.external_data_source_format == "CSV" ? {
    skip_leading_rows = 1
    field_delimiter   = "|"
  } : null

  dataset_kms_key_name = module.bigquery_dataset.customer_managed_key_id

  depends_on = [
    google_storage_bucket_iam_member.big_lake_connection_gcs_binding,
    google_storage_bucket_object.test_file,
    time_sleep.wait_for_5_seconds_after_creating_test_file
  ]
}

#tfsec:ignore:google-storage-enable-ubla
#tfsec:ignore:google-storage-bucket-encryption-customer-key
resource "google_storage_bucket" "big_lake_data_source" {
  #checkov:skip=CKV_GCP_114:This is an ephemeral example not meant for real-world usage.
  #checkov:skip=CKV_GCP_29:This is an ephemeral example not meant for real-world usage.
  #checkov:skip=CKV_GCP_62:This is an ephemeral example not meant for real-world usage.
  #checkov:skip=CKV_GCP_78:This is an ephemeral example not meant for real-world usage.

  location = local.google_region_jakarta
  name     = "big_lake_data_source-${local.file_extension}-${random_id.big_lake_data_source_random_id.hex}"
}

resource "random_id" "big_lake_data_source_random_id" {
  byte_length = 4
}

resource "google_storage_bucket_iam_member" "big_lake_connection_gcs_binding" {
  bucket = google_storage_bucket.big_lake_data_source.id
  member = "serviceAccount:${module.big_lake_connection.service_account_id}"
  role   = "roles/storage.objectUser"

  depends_on = [time_sleep.wait_for_big_lake_connection_service_account]
}

resource "google_storage_bucket_object" "test_file" {
  bucket       = google_storage_bucket.big_lake_data_source.id
  name         = "year=2024/month=2/day=6/test.${local.file_extension}"
  source       = "./test.${local.file_extension}"
  content_type = "text/plain"

  depends_on = [
    google_storage_bucket_iam_member.big_lake_connection_gcs_binding
  ]
}

resource "time_sleep" "wait_for_5_seconds_after_creating_test_file" {
  depends_on = [google_storage_bucket_object.test_file]

  create_duration = "5s"
}
