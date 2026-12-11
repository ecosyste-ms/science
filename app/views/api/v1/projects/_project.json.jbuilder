json.extract! project, :id, :name, :description, :last_synced_at, :repository, :owner, :packages, :commits, :issues_stats, :events, :keywords, :dependencies, :score, :science_score, :science_score_breakdown, :created_at, :updated_at, :avatar_url, :language, :category, :sub_category, :monthly_downloads, :funding_links, :readme_doi_urls, :arxiv_ids, :orcids, :works, :citation_counts, :total_citations, :keywords_from_contributors
json.url project.url
json.registry_record_url project.registry_record&.record_url
json.project_url api_v1_project_url(project, format: :json)
json.html_url project_url(project)
json.releases_url api_v1_project_releases_url(project)
if project.citation_export_available?
  json.bibtex_url export_project_url(project, format: 'bibtex')
  json.apalike_url export_project_url(project, format: 'apalike')
  json.csl_url export_project_url(project, format: 'csl')
end
json.fields project.open_alex_fields_with_scores do |field, score|
  json.id field.openalex_id
  json.name field.name
  json.domain field.domain_display_name
  json.score score.round(6)
end
