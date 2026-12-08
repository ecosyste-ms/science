require 'sidekiq/web'
require 'sidekiq-status/web'

Sidekiq::Web.use Rack::Auth::Basic do |username, password|
  ActiveSupport::SecurityUtils.secure_compare(::Digest::SHA256.hexdigest(username), ::Digest::SHA256.hexdigest(ENV["SIDEKIQ_USERNAME"])) &
    ActiveSupport::SecurityUtils.secure_compare(::Digest::SHA256.hexdigest(password), ::Digest::SHA256.hexdigest(ENV["SIDEKIQ_PASSWORD"]))
end if Rails.env.production?

Rails.application.routes.draw do
  mount Rswag::Ui::Engine => '/docs'
  mount Rswag::Api::Engine => '/docs'
  
  mount Sidekiq::Web => "/sidekiq"
  mount PgHero::Engine, at: "pghero"

  namespace :api, :defaults => {:format => :json} do
    namespace :v1 do
      namespace :discovery do
        resources :runs, only: %i[index show]
        resources :candidates, only: %i[index show]
      end
      resources :research_organizations, only: %i[index show] do
        collection { get :accounts }
        member do
          get :owners
          get :projects
          get :packages
        end
      end
      resources :swhids, only: [:index]
      get "software/lookup", to: "software#lookup"
      get "software/products", to: "software#products"
      get "software/search", to: "software#search"
      resources :packages, only: [:index] do
        collection { post :bulk_lookup }
        member { get :repositories }
        resources :versions, only: [:index, :show], controller: :package_versions
      end
      resources :issues do
        collection do
          get :good_first_issue_counts
        end
      end
      resources :jobs
      resources :projects, constraints: { id: /.*/ }, only: [:index, :show] do
        resources :releases, only: [:index, :show]
        collection do
          post :bulk_lookup
          get :lookup
          get :packages
          get :search
          get :names
          get :search_seeds
        end
        member do
          get :ping
          get :search_context
          get :swhids
          get :external_identifiers
        end
      end
    end
  end

  resources :projects, constraints: { id: /.*/ }, only: [:index, :show] do
    resource :admission, controller: "catalogue/admissions", only: %i[show create update]
    collection do
      get :lookup
      get :packages
      get :search
      get :joss
      get :codemeta
      get :citation
      get :zenodo
      get :codemeta_csv
      get :citation_csv
      get :zenodo_csv
    end
    member do
      get :export
    end
    resources :releases, only: [:index, :show]
  end

  resources :releases, only: [:index]

  resources :swhids, only: [:index]

  resources :packages, only: [:index]

  resources :models, only: [:index]
  resources :clues, only: [:index]

  resources :issues, only: [:index]

  resources :authors, only: [:index, :show]
  
  resources :contributors, only: [:index, :show] 

  get "/domains/:slug", to: "fields#domain", as: :open_alex_domain
  resources :fields, only: [:index, :show], param: :slug

  resources :categories, only: [:index, :show] do
    member do
      get '/:sub_category', action: :show, as: :sub_category
    end
  end

  resources :exports, only: [:index], path: 'open-data'

  get '/research-organizations/accounts', to: 'owners#research_organizations', as: :research_organization_accounts
  resources :research_organizations, path: 'research-organizations', only: %i[index show] do
    member do
      get :owners
      get :projects
      get :packages
    end
  end
  get '/institutional-owners', to: redirect('/research-organizations'), as: :institutional_owners

  resources :hosts, constraints: { id: /.*/ }, only: [:index, :show] do
    resources :owners, only: [:index, :show]
  end

  get '/404', to: 'errors#not_found'
  get '/422', to: 'errors#unprocessable'
  get '/500', to: 'errors#internal'

  root "home#index"
  resources :catalogue_admissions, controller: "catalogue/admissions", path: "catalogue-admissions", only: :index
  resources :jev_discoveries, controller: "jev/discoveries", path: "discovery-review", only: %i[index show update]
end
