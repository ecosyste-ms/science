# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_14_093000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "citext"
  enable_extension "pg_catalog.plpgsql"
  enable_extension "pg_stat_statements"
  enable_extension "pg_trgm"

  create_table "author_developer_account_links", force: :cascade do |t|
    t.bigint "author_id", null: false
    t.decimal "confidence", precision: 6, scale: 5
    t.datetime "created_at", null: false
    t.boolean "deterministic", default: true, null: false
    t.bigint "developer_account_id", null: false
    t.jsonb "evidence", default: {}, null: false
    t.string "matching_method", null: false
    t.bigint "project_author_id"
    t.bigint "project_contributor_id"
    t.bigint "project_id"
    t.string "source", null: false
    t.string "source_digest", null: false
    t.string "source_key", null: false
    t.datetime "updated_at", null: false
    t.index ["author_id", "developer_account_id"], name: "idx_on_author_id_developer_account_id_4aa3efdd55"
    t.index ["developer_account_id", "author_id"], name: "index_author_account_links_on_account_and_author"
    t.index ["project_id", "source"], name: "index_author_developer_account_links_on_project_id_and_source", where: "(project_id IS NOT NULL)"
    t.index ["source", "source_key"], name: "index_author_account_links_on_source_key", unique: true
  end

  create_table "author_identifiers", force: :cascade do |t|
    t.bigint "author_id", null: false
    t.datetime "created_at", null: false
    t.boolean "publicly_visible", default: false, null: false
    t.string "scheme", null: false
    t.datetime "updated_at", null: false
    t.citext "value", null: false
    t.index ["author_id", "scheme", "value"], name: "index_author_identifiers_on_author_and_value"
    t.index ["scheme", "value"], name: "index_author_identifiers_on_scheme_and_value", unique: true
  end

  create_table "authors", force: :cascade do |t|
    t.citext "canonical_key", null: false
    t.datetime "created_at", null: false
    t.text "display_name"
    t.integer "public_evidence_count", default: 0, null: false
    t.datetime "updated_at", null: false
    t.index "lower(COALESCE(NULLIF(btrim(display_name), ''::text), (canonical_key)::text)), id", name: "index_authors_on_public_alphabetical", where: "(public_evidence_count > 0)"
    t.index ["canonical_key"], name: "index_authors_on_canonical_key", unique: true
  end

  create_table "catalogue_admissions", force: :cascade do |t|
    t.bigint "project_id"
    t.bigint "source_discovery_id"
    t.string "repository_url", null: false
    t.string "decision", null: false
    t.text "reason", null: false
    t.string "reviewed_by", null: false
    t.datetime "reviewed_at", null: false
    t.jsonb "evidence", default: {}, null: false
    t.jsonb "history", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["decision", "project_id"], name: "index_catalogue_admissions_on_decision_and_project_id"
    t.index ["project_id"], name: "index_catalogue_admissions_on_project_id", unique: true
    t.index ["source_discovery_id"], name: "index_catalogue_admissions_on_source_discovery_id"
  end

  create_table "collections", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "description"
    t.string "name"
    t.integer "projects_count", default: 0, null: false
    t.datetime "updated_at", null: false
    t.string "url"
  end

  create_table "contributors", force: :cascade do |t|
    t.string "categories", default: [], array: true
    t.datetime "created_at", null: false
    t.string "email"
    t.datetime "last_synced_at"
    t.string "login"
    t.string "name"
    t.json "profile", default: {}
    t.integer "reviewed_project_ids", default: [], array: true
    t.integer "reviewed_projects_count"
    t.string "sub_categories", default: [], array: true
    t.string "topics", default: [], array: true
    t.datetime "updated_at", null: false
    t.index ["email"], name: "index_contributors_on_email"
  end

  create_table "dependencies", force: :cascade do |t|
    t.float "average_ranking"
    t.integer "count"
    t.datetime "created_at", null: false
    t.string "ecosystem"
    t.string "name"
    t.json "package", default: {}
    t.integer "project_id"
    t.string "repository_url"
    t.datetime "updated_at", null: false
  end

  create_table "developer_account_identifiers", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "developer_account_id", null: false
    t.bigint "host_id", null: false
    t.string "scheme", null: false
    t.datetime "updated_at", null: false
    t.citext "value", null: false
    t.index ["developer_account_id", "scheme", "value"], name: "index_developer_account_identifiers_on_account_and_value"
    t.index ["host_id", "scheme", "value"], name: "index_developer_account_identifiers_on_host_and_value", unique: true
  end

  create_table "developer_accounts", force: :cascade do |t|
    t.string "account_kind", null: false
    t.citext "canonical_key", null: false
    t.datetime "created_at", null: false
    t.citext "email"
    t.bigint "host_id", null: false
    t.citext "login"
    t.text "name"
    t.bigint "owner_id"
    t.string "provider_uuid"
    t.datetime "updated_at", null: false
    t.index ["canonical_key"], name: "index_developer_accounts_on_canonical_key", unique: true
    t.index ["host_id", "login"], name: "index_developer_accounts_on_host_id_and_login", where: "(login IS NOT NULL)"
    t.index ["owner_id"], name: "index_developer_accounts_on_owner_id", unique: true, where: "(owner_id IS NOT NULL)"
  end

  create_table "external_project_syncs", force: :cascade do |t|
    t.bigint "project_id", null: false
    t.datetime "requested_at", null: false
    t.datetime "completed_at"
    t.datetime "next_attempt_at", null: false
    t.string "lease_token"
    t.datetime "lease_expires_at"
    t.text "last_error"
    t.index ["next_attempt_at", "id"], name: "index_external_project_syncs_pending", where: "((completed_at IS NULL) OR (requested_at > completed_at))"
    t.index ["next_attempt_at", "id"], name: "index_external_project_syncs_retries", where: "(((completed_at IS NULL) OR (requested_at > completed_at)) AND (last_error IS NOT NULL))"
    t.index ["project_id"], name: "index_external_project_syncs_on_project_id", unique: true
  end

  create_table "external_software_imports", force: :cascade do |t|
    t.string "source", null: false
    t.string "cursor"
    t.integer "page_size", default: 100, null: false
    t.jsonb "pending_ids", default: [], null: false
    t.integer "pages_processed", default: 0, null: false
    t.integer "items_processed", default: 0, null: false
    t.datetime "started_at", null: false
    t.datetime "completed_at"
    t.datetime "next_run_at", null: false
    t.string "lease_token"
    t.datetime "lease_expires_at"
    t.text "last_error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "pending_records", default: [], null: false
    t.string "pending_next_cursor"
    t.datetime "page_retrieved_at"
    t.index ["source"], name: "index_external_software_imports_on_source", unique: true
  end

  create_table "external_software_records", force: :cascade do |t|
    t.string "source", null: false
    t.string "identifier", null: false
    t.string "status", default: "pending", null: false
    t.jsonb "metadata", default: {}, null: false
    t.datetime "retrieved_at"
    t.datetime "attempted_at"
    t.datetime "next_refresh_at", null: false
    t.text "last_error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "next_discovery_at", default: -> { "CURRENT_TIMESTAMP" }
    t.datetime "discovered_at"
    t.jsonb "discovery_result", default: {}, null: false
    t.text "discovery_error"
    t.string "collection_url"
    t.string "concept_identifier"
    t.text "registry_keys", default: [], null: false, array: true
    t.index ["next_discovery_at", "id"], name: "index_external_records_pending_discovery", where: "(((status)::text = 'ok'::text) AND (next_discovery_at IS NOT NULL))"
    t.index ["registry_keys"], name: "index_external_software_records_on_registry_keys", using: :gin
    t.index ["source", "identifier"], name: "index_external_software_records_on_source_and_identifier", unique: true
    t.index ["source", "next_refresh_at", "id"], name: "index_external_software_records_on_refresh"
  end

  create_table "fields", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.text "description"
    t.string "domain", null: false
    t.text "indicators", default: [], array: true
    t.text "keywords", default: [], array: true
    t.string "name", null: false
    t.string "openalex_id"
    t.text "packages", default: [], array: true
    t.datetime "updated_at", null: false
    t.index ["domain"], name: "index_fields_on_domain"
    t.index ["name"], name: "index_fields_on_name", unique: true
    t.index ["openalex_id"], name: "index_fields_on_openalex_id", unique: true
  end

  create_table "hosts", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "kind"
    t.text "last_error"
    t.string "name"
    t.integer "owners_count", default: 0
    t.integer "repositories_count", default: 0
    t.integer "response_time"
    t.string "status"
    t.datetime "status_checked_at"
    t.datetime "updated_at", null: false
    t.string "url"
    t.string "version"
    t.index ["name"], name: "index_hosts_on_name", unique: true
  end

  create_table "issues", force: :cascade do |t|
    t.string "assignees"
    t.string "author_association"
    t.string "body"
    t.datetime "closed_at"
    t.string "closed_by"
    t.integer "comments_count"
    t.datetime "created_at", null: false
    t.json "dependency_metadata"
    t.string "html_url"
    t.string "labels", default: [], array: true
    t.string "labels_raw"
    t.boolean "locked"
    t.datetime "merged_at"
    t.string "node_id"
    t.integer "number"
    t.integer "project_id"
    t.boolean "pull_request"
    t.string "state"
    t.string "state_reason"
    t.integer "time_to_close"
    t.string "title"
    t.datetime "updated_at", null: false
    t.string "url"
    t.string "user"
    t.string "uuid"
    t.index ["project_id"], name: "index_issues_on_project_id"
  end

  create_table "jev_discoveries", force: :cascade do |t|
    t.bigint "jev_run_id", null: false
    t.bigint "project_id"
    t.string "repository_url", null: false
    t.string "source", null: false
    t.string "sampling_method", null: false
    t.string "sample_group", null: false
    t.jsonb "source_metadata", default: {}, null: false
    t.jsonb "evidence", default: {}, null: false
    t.string "evidence_fingerprint"
    t.string "status", default: "pending_screen", null: false
    t.string "classification", default: "uncertain", null: false
    t.float "strict_probability"
    t.float "implementation_probability"
    t.bigint "screen_request_id"
    t.bigint "enrich_request_id"
    t.string "screen_band"
    t.boolean "control", default: false, null: false
    t.float "control_probability"
    t.boolean "enrichment_selected", default: false, null: false
    t.string "enrichment_reason"
    t.integer "screen_attempts", default: 0, null: false
    t.integer "enrich_attempts", default: 0, null: false
    t.datetime "next_attempt_at"
    t.datetime "lease_until"
    t.string "processing_token"
    t.text "last_error"
    t.text "enrichment_error"
    t.datetime "screened_at"
    t.datetime "enriched_at"
    t.datetime "next_check_at"
    t.string "review_state", default: "unreviewed", null: false
    t.text "review_notes"
    t.string "reviewed_by"
    t.datetime "reviewed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "review_purpose"
    t.string "review_implementation"
    t.string "review_catalogue_value"
    t.index "jev_run_id, ((evidence #>> '{repository_identity,status}'::text[]))", name: "index_jev_discoveries_identity"
    t.index ["enrich_request_id"], name: "index_jev_discoveries_on_enrich_request_id"
    t.index ["jev_run_id", "classification", "review_state"], name: "index_jev_discoveries_review"
    t.index ["jev_run_id", "repository_url"], name: "index_jev_discoveries_on_jev_run_id_and_repository_url", unique: true
    t.index ["jev_run_id", "review_catalogue_value", "id"], name: "index_jev_discoveries_review_catalogue_value", where: "(review_catalogue_value IS NOT NULL)"
    t.index ["jev_run_id", "review_implementation", "id"], name: "index_jev_discoveries_review_implementation", where: "(review_implementation IS NOT NULL)"
    t.index ["jev_run_id", "review_purpose", "id"], name: "index_jev_discoveries_review_purpose", where: "(review_purpose IS NOT NULL)"
    t.index ["jev_run_id", "status", "next_attempt_at"], name: "index_jev_discoveries_due"
    t.index ["jev_run_id"], name: "index_jev_discoveries_on_jev_run_id"
    t.index ["lease_until"], name: "index_jev_discoveries_on_lease_until"
    t.index ["next_check_at"], name: "index_jev_discoveries_on_next_check_at"
    t.index ["project_id"], name: "index_jev_discoveries_on_project_id"
    t.index ["screen_request_id"], name: "index_jev_discoveries_on_screen_request_id"
  end

  create_table "jev_requests", force: :cascade do |t|
    t.bigint "jev_run_id", null: false
    t.string "digest", null: false
    t.string "cache_digest", null: false
    t.string "stage", null: false
    t.string "model", null: false
    t.string "status", default: "pending", null: false
    t.jsonb "question_versions", default: {}, null: false
    t.jsonb "request_body", default: {}, null: false
    t.jsonb "response_body", default: {}, null: false
    t.jsonb "attempt_log", default: [], null: false
    t.integer "input_tokens"
    t.integer "output_tokens"
    t.integer "attempts", default: 0, null: false
    t.decimal "cost_usd", precision: 14, scale: 8, default: "0.0", null: false
    t.decimal "reserved_usd", precision: 14, scale: 8, default: "0.0", null: false
    t.float "latency_ms"
    t.text "last_error"
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "wire_body"
    t.index ["cache_digest", "status"], name: "index_jev_requests_on_cache_digest_and_status"
    t.index ["digest"], name: "index_jev_requests_on_digest", unique: true
    t.index ["jev_run_id", "stage", "status"], name: "index_jev_requests_on_jev_run_id_and_stage_and_status"
    t.index ["jev_run_id"], name: "index_jev_requests_on_jev_run_id"
  end

  create_table "jev_runs", force: :cascade do |t|
    t.string "name", null: false
    t.string "status", default: "running", null: false
    t.string "seed", null: false
    t.integer "target_count", null: false
    t.boolean "sampling_complete", default: false, null: false
    t.jsonb "sampling_state", default: {}, null: false
    t.jsonb "settings", default: {}, null: false
    t.decimal "budget_usd", precision: 14, scale: 8, null: false
    t.decimal "spent_usd", precision: 14, scale: 8, default: "0.0", null: false
    t.decimal "reserved_usd", precision: 14, scale: 8, default: "0.0", null: false
    t.text "last_error"
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["name"], name: "index_jev_runs_on_name", unique: true
    t.index ["status"], name: "index_jev_runs_on_status"
  end

  create_table "joss_vocabulary_models", force: :cascade do |t|
    t.jsonb "config", default: {}, null: false
    t.datetime "created_at", null: false
    t.jsonb "diagnostics", default: {}, null: false
    t.jsonb "source_counts", default: {}, null: false
    t.jsonb "term_weights", default: {}, null: false
    t.datetime "updated_at", null: false
    t.index ["created_at"], name: "index_joss_vocabulary_models_on_created_at"
  end

  create_table "journal_paper_enrichments", force: :cascade do |t|
    t.bigint "paper_id", null: false
    t.string "status", default: "pending", null: false
    t.datetime "checked_at"
    t.datetime "next_attempt_at", null: false
    t.string "lease_token"
    t.datetime "lease_expires_at"
    t.text "last_error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["next_attempt_at", "id"], name: "index_journal_paper_enrichments_on_next_attempt_at_and_id"
    t.index ["paper_id"], name: "index_journal_paper_enrichments_on_paper_id", unique: true
    t.index ["status", "next_attempt_at"], name: "index_journal_paper_enrichments_on_status_and_next_attempt_at"
  end

  create_table "mention_sources", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "mention_id", null: false
    t.jsonb "raw_data", default: {}, null: false
    t.string "source", null: false
    t.string "source_digest", null: false
    t.string "source_identifier", null: false
    t.datetime "updated_at", null: false
    t.index ["mention_id", "source"], name: "index_mention_sources_on_mention_id_and_source", unique: true
    t.index ["source", "source_identifier"], name: "index_mention_sources_on_source_and_source_identifier", unique: true
  end

  create_table "mentions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "created_by_source"
    t.integer "paper_id"
    t.integer "project_id"
    t.datetime "updated_at", null: false
    t.index ["paper_id", "project_id"], name: "index_mentions_on_paper_and_project"
    t.index ["project_id"], name: "index_mentions_on_project_id"
  end

  create_table "open_alex_topics", force: :cascade do |t|
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.text "description"
    t.string "display_name", null: false
    t.string "domain_id", null: false
    t.string "domain_name", null: false
    t.string "field_id", null: false
    t.string "field_name", null: false
    t.text "keywords", default: [], null: false, array: true
    t.string "openalex_id", null: false
    t.date "source_updated_at"
    t.string "subfield_id", null: false
    t.string "subfield_name", null: false
    t.datetime "updated_at", null: false
    t.index ["active"], name: "index_open_alex_topics_on_active"
    t.index ["domain_id"], name: "index_open_alex_topics_on_domain_id"
    t.index ["field_id"], name: "index_open_alex_topics_on_field_id"
    t.index ["openalex_id"], name: "index_open_alex_topics_on_openalex_id", unique: true
    t.index ["subfield_id"], name: "index_open_alex_topics_on_subfield_id"
  end

  create_table "owner_research_organizations", force: :cascade do |t|
    t.bigint "owner_id", null: false
    t.bigint "research_organization_id", null: false
    t.string "source", null: false
    t.string "relationship", default: "repository_owner", null: false
    t.string "match_method", null: false
    t.string "match_status", null: false
    t.jsonb "evidence", default: {}, null: false
    t.datetime "observed_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["owner_id", "research_organization_id", "source", "relationship"], name: "index_owner_research_organizations_on_identity", unique: true
    t.index ["research_organization_id"], name: "index_owner_research_organizations_on_research_organization_id"
  end

  create_table "owners", force: :cascade do |t|
    t.string "company"
    t.datetime "created_at", null: false
    t.string "description"
    t.string "email"
    t.integer "followers"
    t.integer "following"
    t.boolean "hidden"
    t.integer "host_id"
    t.string "icon_url"
    t.citext "institutional_domain"
    t.string "kind"
    t.datetime "last_synced_at"
    t.string "location"
    t.string "login"
    t.json "metadata", default: {}
    t.string "name"
    t.integer "projects_count", default: 0, null: false
    t.datetime "repositories_checked_at"
    t.integer "repositories_count", default: 0
    t.bigint "total_stars"
    t.string "twitter"
    t.datetime "updated_at", null: false
    t.string "uuid"
    t.string "website"
    t.index "host_id, lower((login)::text)", name: "index_owners_on_host_id_lower_login", unique: true
    t.index ["host_id", "uuid"], name: "index_owners_on_host_id_uuid", unique: true
    t.index ["institutional_domain"], name: "index_owners_on_institutional_domain", where: "(institutional_domain IS NOT NULL)"
    t.index ["last_synced_at"], name: "index_owners_on_last_synced_at"
    t.index ["repositories_checked_at"], name: "index_owners_on_repositories_checked_at"
  end

  create_table "package_papers", force: :cascade do |t|
    t.bigint "package_id", null: false
    t.bigint "paper_id", null: false
    t.string "role", null: false
    t.jsonb "evidence", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["package_id", "paper_id", "role"], name: "index_package_papers_on_package_id_and_paper_id_and_role", unique: true
    t.index ["paper_id"], name: "index_package_papers_on_paper_id"
  end

  create_table "package_projects", force: :cascade do |t|
    t.bigint "package_id", null: false
    t.bigint "project_id", null: false
    t.string "role", null: false
    t.jsonb "evidence", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["package_id", "project_id", "role"], name: "index_package_projects_on_package_id_and_project_id_and_role", unique: true
    t.index ["project_id"], name: "index_package_projects_on_project_id"
  end

  create_table "package_registries", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.boolean "default", default: false, null: false
    t.string "ecosystem", null: false
    t.datetime "ecosystems_updated_at"
    t.jsonb "metadata", default: {}, null: false
    t.string "name", null: false
    t.string "purl_type", null: false
    t.datetime "updated_at", null: false
    t.string "url", null: false
    t.index "lower((ecosystem)::text)", name: "index_package_registries_on_default_ecosystem", unique: true, where: "(\"default\" = true)"
    t.index "lower((ecosystem)::text)", name: "index_package_registries_on_lower_ecosystem"
    t.index "lower((name)::text)", name: "index_package_registries_on_lower_name", unique: true
    t.index "lower((purl_type)::text)", name: "index_package_registries_on_lower_purl_type"
    t.index "lower((url)::text)", name: "index_package_registries_on_lower_url", unique: true
  end

  create_table "package_versions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.text "documentation_url"
    t.text "download_url"
    t.datetime "ecosystems_created_at"
    t.bigint "ecosystems_id", null: false
    t.datetime "ecosystems_updated_at"
    t.datetime "fetched_at", null: false
    t.boolean "immutable"
    t.text "integrity"
    t.text "licenses"
    t.jsonb "metadata", default: {}, null: false
    t.string "number", null: false
    t.bigint "package_id", null: false
    t.datetime "published_at"
    t.text "purl"
    t.text "registry_url"
    t.jsonb "related_tag"
    t.bigint "release_id"
    t.string "release_match_method"
    t.string "status"
    t.datetime "updated_at", null: false
    t.jsonb "publication_evidence"
    t.index "package_id, lower((number)::text)", name: "index_package_versions_on_package_and_number", unique: true
    t.index ["package_id", "ecosystems_id"], name: "index_package_versions_on_package_id_and_ecosystems_id", unique: true
    t.index ["package_id", "published_at", "id"], name: "index_package_versions_on_package_and_date", order: { published_at: "DESC NULLS LAST", id: :desc }
    t.index ["release_id"], name: "index_package_versions_on_release_id"
  end

  create_table "packages", force: :cascade do |t|
    t.float "average_top_percentage"
    t.datetime "created_at", null: false
    t.float "dependent_repositories_top_percentage"
    t.datetime "ecosystems_checked_at"
    t.text "ecosystems_error"
    t.integer "ecosystems_error_count", default: 0, null: false
    t.bigint "ecosystems_id"
    t.integer "ecosystems_miss_count", default: 0, null: false
    t.datetime "ecosystems_retry_at"
    t.datetime "ecosystems_sync_started_at"
    t.string "ecosystems_sync_status"
    t.datetime "ecosystems_updated_at"
    t.bigint "general_dependent_repositories_count"
    t.jsonb "metadata", default: {}, null: false
    t.string "name", null: false
    t.string "namespace"
    t.bigint "package_registry_id", null: false
    t.bigint "published_by_project_id"
    t.text "purl"
    t.datetime "ranking_metadata_normalized_at"
    t.datetime "repository_checked_at"
    t.text "repository_match_error"
    t.text "repository_url"
    t.datetime "updated_at", null: false
    t.jsonb "version_sync_state", default: {}, null: false
    t.index ["ecosystems_checked_at"], name: "index_packages_pending_ecosystems_sync", where: "(ecosystems_checked_at IS NULL)"
    t.index ["ecosystems_id"], name: "index_packages_on_ecosystems_id", unique: true, where: "(ecosystems_id IS NOT NULL)"
    t.index ["ecosystems_retry_at"], name: "index_packages_on_ecosystems_retry_at", where: "(ecosystems_retry_at IS NOT NULL)"
    t.index ["ecosystems_sync_started_at"], name: "index_packages_on_ecosystems_sync_started_at", where: "(ecosystems_sync_started_at IS NOT NULL)"
    t.index ["package_registry_id", "name"], name: "index_packages_on_registry_and_name", unique: true
    t.index ["published_by_project_id"], name: "index_packages_on_published_by_project_id"
    t.index ["purl"], name: "index_packages_on_purl", unique: true, where: "(purl IS NOT NULL)"
    t.index ["ranking_metadata_normalized_at"], name: "index_packages_pending_ranking_metadata_normalization", where: "(ranking_metadata_normalized_at IS NULL)"
    t.index ["repository_checked_at"], name: "index_packages_on_repository_checked_at"
  end

  create_table "paper_authors", force: :cascade do |t|
    t.text "affiliation"
    t.bigint "author_id"
    t.string "author_match_kind"
    t.datetime "created_at", null: false
    t.text "display_name"
    t.citext "email"
    t.text "family_names"
    t.text "given_names"
    t.string "orcid"
    t.bigint "paper_id", null: false
    t.integer "position", null: false
    t.jsonb "raw_data", default: {}, null: false
    t.string "role", null: false
    t.string "source", null: false
    t.string "source_digest", null: false
    t.string "source_path", null: false
    t.datetime "updated_at", null: false
    t.index ["author_id", "paper_id", "role"], name: "index_paper_authors_on_author_id_and_paper_id_and_role", where: "(author_id IS NOT NULL)"
    t.index ["email"], name: "index_paper_authors_on_email", where: "(email IS NOT NULL)"
    t.index ["orcid"], name: "index_paper_authors_on_orcid", where: "(orcid IS NOT NULL)"
    t.index ["paper_id", "source", "role", "position"], name: "index_paper_authors_on_snapshot_position", unique: true
  end

  create_table "paper_identifiers", force: :cascade do |t|
    t.bigint "paper_id", null: false
    t.string "source", null: false
    t.string "identifier", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["paper_id"], name: "index_paper_identifiers_on_paper_id"
    t.index ["source", "identifier"], name: "index_paper_identifiers_on_source_and_identifier", unique: true
  end

  create_table "papers", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "doi"
    t.datetime "last_synced_at"
    t.integer "mentions_count", default: 0
    t.json "openalex_data"
    t.string "openalex_id"
    t.datetime "publication_date"
    t.string "title"
    t.datetime "updated_at", null: false
    t.text "urls", default: [], array: true
    t.index "lower((doi)::text)", name: "index_papers_on_lower_doi"
    t.index "lower((openalex_id)::text)", name: "index_papers_on_lower_openalex_id"
    t.index ["doi"], name: "index_papers_on_doi"
    t.index ["urls"], name: "index_papers_on_urls", using: :gin
  end

  create_table "project_authors", force: :cascade do |t|
    t.text "affiliation"
    t.bigint "author_id"
    t.string "author_kind", null: false
    t.string "author_match_kind"
    t.string "authorship_kind", null: false
    t.datetime "created_at", null: false
    t.text "display_name"
    t.citext "email"
    t.text "family_names"
    t.text "given_names"
    t.string "orcid"
    t.integer "position", null: false
    t.bigint "project_id", null: false
    t.jsonb "raw_data", default: {}, null: false
    t.string "source", null: false
    t.string "source_digest", null: false
    t.string "source_path", null: false
    t.datetime "updated_at", null: false
    t.index ["author_id", "project_id"], name: "index_project_authors_on_author_id_and_project_id", where: "(author_id IS NOT NULL)"
    t.index ["email"], name: "index_project_authors_on_email", where: "(email IS NOT NULL)"
    t.index ["orcid"], name: "index_project_authors_on_orcid", where: "(orcid IS NOT NULL)"
    t.index ["project_id", "source", "authorship_kind", "position"], name: "index_project_authors_on_snapshot_position", unique: true
  end

  create_table "project_contributors", force: :cascade do |t|
    t.string "account_kind", null: false
    t.bigint "author_id"
    t.string "author_match_kind"
    t.string "classification_reason"
    t.bigint "contributions_count", default: 0, null: false
    t.datetime "created_at", null: false
    t.bigint "developer_account_id"
    t.string "developer_account_match_kind"
    t.citext "email"
    t.citext "login"
    t.text "name"
    t.bigint "owner_id"
    t.bigint "project_id", null: false
    t.string "provider_uuid"
    t.jsonb "raw_data", default: {}, null: false
    t.string "source", null: false
    t.string "source_digest", null: false
    t.string "source_key", null: false
    t.datetime "updated_at", null: false
    t.index ["author_id", "project_id"], name: "index_project_contributors_on_author_id_and_project_id", where: "(author_id IS NOT NULL)"
    t.index ["developer_account_id", "project_id"], name: "index_project_contributors_on_account_and_project", where: "(developer_account_id IS NOT NULL)"
    t.index ["email"], name: "index_project_contributors_on_email", where: "(email IS NOT NULL)"
    t.index ["login"], name: "index_project_contributors_on_login", where: "(login IS NOT NULL)"
    t.index ["owner_id"], name: "index_project_contributors_on_owner_id"
    t.index ["project_id", "source", "source_key"], name: "index_project_contributors_on_source_key", unique: true
    t.index ["provider_uuid"], name: "index_project_contributors_on_provider_uuid", where: "(provider_uuid IS NOT NULL)"
  end

  create_table "project_dependencies", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.boolean "direct", default: false, null: false
    t.string "ecosystem", null: false
    t.jsonb "metadata", default: {}, null: false
    t.bigint "package_id"
    t.string "package_name", null: false
    t.datetime "package_resolution_attempted_at"
    t.text "package_resolution_error"
    t.bigint "project_id", null: false
    t.text "purl"
    t.datetime "updated_at", null: false
    t.index ["ecosystem", "package_name"], name: "index_project_dependencies_failed_name_resolution", where: "((package_id IS NULL) AND (purl IS NULL) AND (package_resolution_error IS NOT NULL))"
    t.index ["ecosystem", "package_name"], name: "index_project_dependencies_on_package_coordinates"
    t.index ["ecosystem", "package_name"], name: "index_project_dependencies_pending_name_resolution", where: "((package_id IS NULL) AND (purl IS NULL) AND (package_resolution_attempted_at IS NULL))"
    t.index ["package_id"], name: "index_project_dependencies_on_package_id"
    t.index ["project_id", "ecosystem", "package_name"], name: "index_project_dependencies_on_unresolved_name", unique: true, where: "((package_id IS NULL) AND (purl IS NULL))"
    t.index ["project_id", "package_id"], name: "index_project_dependencies_on_direct_resolved_package", where: "(direct AND (package_id IS NOT NULL))"
    t.index ["project_id", "package_id"], name: "index_project_dependencies_on_resolved_package", unique: true, where: "(package_id IS NOT NULL)"
    t.index ["project_id", "purl"], name: "index_project_dependencies_on_unresolved_purl", unique: true, where: "((package_id IS NULL) AND (purl IS NOT NULL))"
    t.index ["project_id"], name: "index_project_dependencies_on_project_id"
    t.index ["purl"], name: "index_project_dependencies_failed_purl_resolution", where: "((package_id IS NULL) AND (purl IS NOT NULL) AND (package_resolution_error IS NOT NULL))"
    t.index ["purl"], name: "index_project_dependencies_pending_purl_resolution", where: "((package_id IS NULL) AND (purl IS NOT NULL) AND (package_resolution_attempted_at IS NULL))"
  end

  create_table "project_external_software_records", force: :cascade do |t|
    t.bigint "project_id", null: false
    t.bigint "external_software_record_id", null: false
    t.string "relationship", null: false
    t.string "match_status", null: false
    t.jsonb "evidence", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["external_software_record_id", "project_id"], name: "index_project_external_records_on_record_and_project", unique: true
    t.index ["project_id", "id"], name: "index_project_external_records_on_project"
  end

  create_table "project_fields", force: :cascade do |t|
    t.float "confidence_score", default: 0.0, null: false
    t.datetime "created_at", null: false
    t.bigint "field_id", null: false
    t.jsonb "match_signals", default: {}
    t.bigint "project_id", null: false
    t.datetime "updated_at", null: false
    t.index ["confidence_score"], name: "index_project_fields_on_confidence_score"
    t.index ["field_id"], name: "index_project_fields_on_field_id"
    t.index ["project_id", "field_id"], name: "index_project_fields_on_project_id_and_field_id", unique: true
  end

  create_table "project_open_alex_topics", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "open_alex_topic_id", null: false
    t.string "openalex_work_id", null: false
    t.boolean "primary_topic", default: false, null: false
    t.bigint "project_id", null: false
    t.float "score", null: false
    t.string "source", null: false
    t.string "source_identifier", null: false
    t.datetime "updated_at", null: false
    t.index ["open_alex_topic_id", "score"], name: "index_project_open_alex_topics_on_topic_and_score"
    t.index ["openalex_work_id"], name: "index_project_open_alex_topics_on_openalex_work_id"
    t.index ["project_id", "open_alex_topic_id", "source", "source_identifier"], name: "index_project_open_alex_topics_on_assignment", unique: true
    t.index ["project_id", "primary_topic"], name: "index_project_open_alex_topics_on_primary", where: "(primary_topic = true)"
  end

  create_table "project_papers", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.jsonb "evidence", default: [], null: false
    t.bigint "paper_id", null: false
    t.bigint "project_id", null: false
    t.datetime "updated_at", null: false
    t.string "role", default: "implementation", null: false
    t.index ["paper_id"], name: "index_project_papers_on_paper_id"
    t.index ["project_id", "paper_id"], name: "index_project_papers_on_project_id_and_paper_id", unique: true
  end

  create_table "project_repository_aliases", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "project_id", null: false
    t.datetime "updated_at", null: false
    t.citext "url", null: false
    t.index ["project_id", "url"], name: "index_project_repository_aliases_on_project_and_url", unique: true
    t.index ["url"], name: "index_project_repository_aliases_on_url"
  end

  create_table "projects", force: :cascade do |t|
    t.boolean "archived"
    t.text "author_identities_index_error"
    t.integer "author_identities_index_version"
    t.datetime "author_identities_indexed_at"
    t.string "author_identities_source_digest"
    t.jsonb "brief"
    t.string "category"
    t.text "citation_authors_index_error"
    t.integer "citation_authors_index_version"
    t.datetime "citation_authors_indexed_at"
    t.string "citation_authors_source_digest"
    t.text "citation_file"
    t.text "codemeta"
    t.integer "collection_id"
    t.json "commits"
    t.text "contributors_index_error"
    t.integer "contributors_index_version"
    t.datetime "contributors_indexed_at"
    t.string "contributors_source_digest"
    t.datetime "created_at", null: false
    t.json "dependencies"
    t.text "dependencies_index_error"
    t.datetime "dependencies_indexed_at"
    t.json "dependent_repos"
    t.string "description"
    t.boolean "esd", default: false
    t.json "events"
    t.integer "host_id"
    t.json "issues_stats"
    t.json "joss_metadata"
    t.text "joss_publication_index_error"
    t.integer "joss_publication_index_version"
    t.datetime "joss_publication_indexed_at"
    t.string "joss_publication_source_digest"
    t.string "keywords", default: [], array: true
    t.string "keywords_from_contributors", default: [], array: true
    t.string "language"
    t.datetime "last_synced_at"
    t.boolean "matching_criteria"
    t.integer "mentions_count", default: 0
    t.boolean "model", default: false, null: false
    t.string "name"
    t.json "owner"
    t.integer "owner_id"
    t.json "packages"
    t.text "readme"
    t.jsonb "release_sync_state", default: {}, null: false
    t.json "repository"
    t.text "repository_aliases_index_error"
    t.datetime "repository_aliases_indexed_at"
    t.boolean "reviewed"
    t.string "rubric"
    t.float "science_score"
    t.json "science_score_breakdown", default: {}
    t.float "score", default: 0.0
    t.jsonb "search_identifiers"
    t.datetime "search_indexed_at"
    t.text "search_names"
    t.string "sub_category"
    t.jsonb "swhids"
    t.datetime "updated_at", null: false
    t.citext "url"
    t.integer "vote_count", default: 0
    t.integer "vote_score", default: 0
    t.json "works", default: {}
    t.text "zenodo"
    t.bigint "registry_record_id"
    t.bigint "canonical_project_id"
    t.index "((joss_metadata ->> 'doi'::text))", name: "index_projects_on_joss_doi", where: "(joss_metadata IS NOT NULL)"
    t.index ["author_identities_index_version", "id"], name: "index_projects_on_author_identity_version", where: "((science_score >= (20)::double precision) AND ((citation_authors_source_digest IS NOT NULL) OR (contributors_source_digest IS NOT NULL) OR (joss_publication_source_digest IS NOT NULL) OR (author_identities_source_digest IS NOT NULL)))"
    t.index ["canonical_project_id"], name: "index_projects_on_canonical_project_id", where: "(canonical_project_id IS NOT NULL)"
    t.index ["category", "sub_category"], name: "index_projects_on_category_and_sub_category", where: "((category IS NOT NULL) AND (sub_category IS NOT NULL))"
    t.index ["citation_authors_index_version", "id"], name: "index_projects_on_citation_author_version", where: "((science_score >= (20)::double precision) AND ((citation_file ~ '^[[:space:]]*cff-version:'::text) OR ((NULLIF(citation_file, ''::text) IS NOT NULL) AND ((repository #>> '{metadata,files,citation}'::text[]) ~* '[.]cff$'::text)) OR (citation_authors_source_digest IS NOT NULL)))"
    t.index ["collection_id"], name: "index_projects_on_collection_id"
    t.index ["contributors_index_version", "id"], name: "index_projects_on_contributor_version", where: "((science_score >= (20)::double precision) AND (((commits IS NOT NULL) AND (json_typeof((commits -> 'committers'::text)) = 'array'::text)) OR (contributors_source_digest IS NOT NULL)))"
    t.index ["host_id"], name: "index_projects_on_host_id"
    t.index ["id"], name: "index_projects_pending_author_identities", where: "((author_identities_indexed_at IS NULL) AND (author_identities_index_error IS NULL) AND ((science_score >= (20)::double precision) AND ((citation_authors_source_digest IS NOT NULL) OR (contributors_source_digest IS NOT NULL) OR (joss_publication_source_digest IS NOT NULL) OR (author_identities_source_digest IS NOT NULL))))"
    t.index ["id"], name: "index_projects_pending_brief", where: "((repository IS NOT NULL) AND ((brief IS NULL) OR ((NOT (brief ? 'dependencies'::text)) AND (NOT (brief ? 'error'::text)))))"
    t.index ["id"], name: "index_projects_pending_citation_authors", where: "((citation_authors_indexed_at IS NULL) AND (citation_authors_index_error IS NULL) AND ((science_score >= (20)::double precision) AND ((citation_file ~ '^[[:space:]]*cff-version:'::text) OR ((NULLIF(citation_file, ''::text) IS NOT NULL) AND ((repository #>> '{metadata,files,citation}'::text[]) ~* '[.]cff$'::text)) OR (citation_authors_source_digest IS NOT NULL))))"
    t.index ["id"], name: "index_projects_pending_contributors", where: "((contributors_indexed_at IS NULL) AND (contributors_index_error IS NULL) AND ((science_score >= (20)::double precision) AND (((commits IS NOT NULL) AND (json_typeof((commits -> 'committers'::text)) = 'array'::text)) OR (contributors_source_digest IS NOT NULL))))"
    t.index ["id"], name: "index_projects_pending_dependency_index", where: "(((dependencies IS NOT NULL) OR (brief ? 'dependencies'::text)) AND (dependencies_indexed_at IS NULL) AND (dependencies_index_error IS NULL))"
    t.index ["id"], name: "index_projects_pending_joss_publications", where: "((joss_publication_indexed_at IS NULL) AND (joss_publication_index_error IS NULL) AND ((joss_metadata IS NOT NULL) OR (joss_publication_source_digest IS NOT NULL)))"
    t.index ["id"], name: "index_projects_pending_repository_aliases", where: "((repository IS NOT NULL) AND (repository_aliases_indexed_at IS NULL))"
    t.index ["id"], name: "index_projects_with_doi_seeds", where: "(search_identifiers ? 'doi'::text)"
    t.index ["joss_publication_index_version", "id"], name: "index_projects_on_joss_publication_version", where: "((joss_metadata IS NOT NULL) OR (joss_publication_source_digest IS NOT NULL))"
    t.index ["keywords"], name: "index_projects_on_keywords", using: :gin
    t.index ["language"], name: "index_projects_on_language"
    t.index ["last_synced_at", "id"], name: "index_projects_on_model_listing", order: { last_synced_at: "DESC NULLS LAST", id: :desc }, where: "model", include: ["owner_id"]
    t.index ["last_synced_at", "id"], name: "index_projects_on_sync_schedule", order: { last_synced_at: "NULLS FIRST" }
    t.index ["name"], name: "index_projects_on_search_name", opclass: :gin_trgm_ops, where: "(science_score > (0)::double precision)", using: :gin
    t.index ["owner_id"], name: "index_projects_on_owner_id"
    t.index ["registry_record_id"], name: "index_projects_on_registry_record_id", unique: true, where: "(registry_record_id IS NOT NULL)"
    t.index ["reviewed"], name: "index_projects_on_reviewed"
    t.index ["science_score"], name: "index_projects_on_science_score"
    t.index ["search_identifiers"], name: "index_projects_on_search_identifiers", opclass: :jsonb_path_ops, using: :gin
    t.index ["search_names"], name: "index_projects_on_search_names", opclass: :gin_trgm_ops, using: :gin
    t.index ["url"], name: "index_projects_on_search_url", opclass: :gin_trgm_ops, where: "(science_score > (0)::double precision)", using: :gin
    t.index ["url"], name: "index_projects_on_url", unique: true
    t.check_constraint "canonical_project_id IS NULL OR url IS NULL AND canonical_project_id <> id", name: "registry_project_alias"
  end

  create_table "releases", force: :cascade do |t|
    t.json "assets"
    t.string "author"
    t.text "body"
    t.datetime "created_at", null: false
    t.text "download_url"
    t.boolean "draft"
    t.datetime "forge_created_at"
    t.string "html_url"
    t.boolean "immutable"
    t.datetime "last_synced_at"
    t.text "manifests_url"
    t.string "name"
    t.boolean "prerelease"
    t.integer "project_id"
    t.datetime "published_at"
    t.text "purl"
    t.datetime "release_fetched_at"
    t.text "release_url"
    t.datetime "tag_fetched_at"
    t.text "tag_html_url"
    t.string "tag_kind"
    t.string "tag_name"
    t.datetime "tag_published_at"
    t.string "tag_sha"
    t.string "tag_url"
    t.string "target_commitish"
    t.datetime "updated_at", null: false
    t.string "uuid"
    t.index "COALESCE(published_at, tag_published_at) DESC NULLS LAST, id DESC", name: "index_releases_on_display_date"
    t.index "project_id, COALESCE(published_at, tag_published_at) DESC NULLS LAST, id DESC", name: "index_releases_on_project_display_date"
    t.index ["project_id", "tag_name"], name: "index_releases_on_unique_project_tag", unique: true
    t.index ["project_id", "uuid"], name: "index_releases_on_unique_project_uuid", unique: true, where: "((uuid IS NOT NULL) AND ((uuid)::text <> ''::text))"
  end

  create_table "research_organization_domains", force: :cascade do |t|
    t.boolean "active", default: false, null: false
    t.datetime "created_at", null: false
    t.citext "domain", null: false
    t.string "external_id", null: false
    t.string "organization_name"
    t.text "organization_types", default: [], null: false, array: true
    t.datetime "published_at"
    t.string "source", null: false
    t.string "source_version", null: false
    t.float "strength", default: 1.0, null: false
    t.datetime "updated_at", null: false
    t.index ["domain"], name: "index_research_organization_domains_on_domain", where: "(active = true)"
    t.index ["source", "active"], name: "index_research_organization_domains_on_source_and_active"
    t.index ["source", "source_version", "domain", "external_id"], name: "index_research_domains_on_source_version_domain_id", unique: true
  end

  create_table "research_organization_imports", force: :cascade do |t|
    t.string "source_version", null: false
    t.string "checksum", null: false
    t.jsonb "source_metadata", default: {}, null: false
    t.datetime "retrieved_at", null: false
    t.bigint "byte_offset", default: 0, null: false
    t.integer "records_processed", default: 0, null: false
    t.boolean "current", default: false, null: false
    t.datetime "completed_at"
    t.string "lease_token"
    t.datetime "lease_expires_at"
    t.text "last_error"
    t.bigint "owner_cursor", default: 0, null: false
    t.bigint "owner_upper_bound"
    t.jsonb "owner_counts", default: {}, null: false
    t.datetime "backfill_completed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "(1)", name: "index_research_organization_imports_on_unfinished", unique: true, where: "(completed_at IS NULL)"
    t.index ["current"], name: "index_research_organization_imports_on_current", unique: true, where: "(current = true)"
    t.index ["source_version"], name: "index_research_organization_imports_on_source_version", unique: true
  end

  create_table "research_organization_relationships", force: :cascade do |t|
    t.bigint "research_organization_import_id", null: false
    t.string "ror_id", null: false
    t.string "related_ror_id", null: false
    t.string "kind", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["research_organization_import_id", "related_ror_id", "kind"], name: "index_research_organization_relationships_on_target"
    t.index ["research_organization_import_id", "ror_id", "kind", "related_ror_id"], name: "index_research_organization_relationships_on_identity", unique: true
  end

  create_table "research_organizations", force: :cascade do |t|
    t.string "ror_id", null: false
    t.bigint "current_import_id"
    t.bigint "pending_import_id"
    t.jsonb "metadata", default: {}, null: false
    t.jsonb "pending_metadata"
    t.text "matching_domains", default: [], null: false, array: true
    t.text "pending_domains", default: [], null: false, array: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "(((metadata -> 'links'::text))::text) gin_trgm_ops", name: "index_research_organizations_on_links", using: :gin
    t.index "(((metadata -> 'names'::text))::text) gin_trgm_ops", name: "index_research_organizations_on_names", using: :gin
    t.index "jsonb_path_query_array(metadata, '$.\"locations\"[*].\"geonames_details\".\"country_code\"'::jsonpath)", name: "index_research_organizations_on_countries", using: :gin
    t.index ["current_import_id"], name: "index_research_organizations_on_current_import_id"
    t.index ["matching_domains"], name: "index_research_organizations_on_matching_domains", using: :gin
    t.index ["pending_import_id"], name: "index_research_organizations_on_pending_import_id"
    t.index ["ror_id"], name: "index_research_organizations_on_ror_id", unique: true
  end

  create_table "votes", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "project_id"
    t.integer "score"
    t.datetime "updated_at", null: false
    t.index ["project_id"], name: "index_votes_on_project_id"
  end

  add_foreign_key "author_developer_account_links", "authors", on_delete: :cascade
  add_foreign_key "author_developer_account_links", "developer_accounts", on_delete: :cascade
  add_foreign_key "author_developer_account_links", "project_authors", on_delete: :cascade
  add_foreign_key "author_developer_account_links", "project_contributors", on_delete: :cascade
  add_foreign_key "author_developer_account_links", "projects", on_delete: :cascade
  add_foreign_key "author_identifiers", "authors", on_delete: :cascade
  add_foreign_key "catalogue_admissions", "jev_discoveries", column: "source_discovery_id", on_delete: :nullify
  add_foreign_key "catalogue_admissions", "projects", on_delete: :nullify
  add_foreign_key "developer_account_identifiers", "developer_accounts", on_delete: :cascade
  add_foreign_key "developer_account_identifiers", "hosts", on_delete: :cascade
  add_foreign_key "developer_accounts", "hosts", on_delete: :cascade
  add_foreign_key "developer_accounts", "owners", on_delete: :nullify
  add_foreign_key "external_project_syncs", "projects", on_delete: :cascade
  add_foreign_key "jev_discoveries", "jev_requests", column: "enrich_request_id"
  add_foreign_key "jev_discoveries", "jev_requests", column: "screen_request_id"
  add_foreign_key "jev_discoveries", "jev_runs"
  add_foreign_key "jev_discoveries", "projects", on_delete: :nullify
  add_foreign_key "jev_requests", "jev_runs"
  add_foreign_key "journal_paper_enrichments", "papers", on_delete: :cascade
  add_foreign_key "mention_sources", "mentions", on_delete: :cascade
  add_foreign_key "owner_research_organizations", "owners", on_delete: :cascade
  add_foreign_key "owner_research_organizations", "research_organizations"
  add_foreign_key "package_papers", "packages"
  add_foreign_key "package_papers", "papers"
  add_foreign_key "package_projects", "packages"
  add_foreign_key "package_projects", "projects"
  add_foreign_key "package_versions", "packages", on_delete: :cascade
  add_foreign_key "package_versions", "releases", on_delete: :nullify
  add_foreign_key "packages", "package_registries"
  add_foreign_key "packages", "projects", column: "published_by_project_id", on_delete: :nullify
  add_foreign_key "paper_authors", "authors", on_delete: :nullify
  add_foreign_key "paper_authors", "papers", on_delete: :cascade
  add_foreign_key "paper_identifiers", "papers"
  add_foreign_key "project_authors", "authors", on_delete: :nullify
  add_foreign_key "project_authors", "projects", on_delete: :cascade
  add_foreign_key "project_contributors", "authors", on_delete: :nullify
  add_foreign_key "project_contributors", "developer_accounts", on_delete: :nullify
  add_foreign_key "project_contributors", "owners", on_delete: :nullify
  add_foreign_key "project_contributors", "projects", on_delete: :cascade
  add_foreign_key "project_dependencies", "packages", on_delete: :nullify
  add_foreign_key "project_dependencies", "projects"
  add_foreign_key "project_external_software_records", "external_software_records", on_delete: :cascade
  add_foreign_key "project_external_software_records", "projects", on_delete: :cascade
  add_foreign_key "project_fields", "fields"
  add_foreign_key "project_fields", "projects"
  add_foreign_key "project_open_alex_topics", "open_alex_topics"
  add_foreign_key "project_open_alex_topics", "projects"
  add_foreign_key "project_papers", "papers"
  add_foreign_key "project_papers", "projects"
  add_foreign_key "project_repository_aliases", "projects"
  add_foreign_key "projects", "external_software_records", column: "registry_record_id"
  add_foreign_key "projects", "projects", column: "canonical_project_id"
  add_foreign_key "research_organization_relationships", "research_organization_imports"
  add_foreign_key "research_organizations", "research_organization_imports", column: "current_import_id"
  add_foreign_key "research_organizations", "research_organization_imports", column: "pending_import_id"
end
