# Controllers made by hand, whose pages are there only where a spec asks for them (MORE_PAGES): a second one for sales, one for the reminders among
# the letters, three without a list or with one whose address takes more, and one with no page.
SampleProject::Admin.controllers(:dispatch) do
  admin_page 'Sale', title: :id, detail: :stage, change: [:urgent], fields: [:remarks]
  get(:index) { admin_list(Sale).records.map { |sale| admin_record_title(sale) }.join(',') }
  get(:show, with: :id) { "Dispatch #{params[:id]}" }
  get(:new) { 'New' }
  %i[edit delete].each { |name| get(name, with: :id) { name.to_s } }
  put(:update, with: :id) { admin_save(sale = admin_find(Sale, params[:id]), params[:sale]) ? admin_saved(sale)['path'] : halt(422) }
  post(:change_many) { admin_change(Sale, params)[:success] ? 'changed' : 'refused' }
  post(:create) { admin_save(Team.new, params[:team]).to_s }
end
SampleProject::Admin.controllers(:reminders) do
  admin_page 'Reminder', title: :title, fields: %i[title buyer_id]
  get(:index) { 'Reminders' }
  get(:show, with: :id) { "Reminder #{params[:id]}" }
  put(:update, with: :id) { admin_save(reminder = admin_find(Reminder, params[:id]), params[:reminder]) ? admin_saved(reminder)['path'] : halt(422) }
end
SampleProject::Admin.controllers(:back, :office, map: '/desk') do
  admin_page 'Sale', fields: [:spare]
  get(:index, provides: %i[html json]) { 'Office' }
  put(:update, map: '/papers/:id') { params[:id] == '1' ? pass : 'the first route' }
  put(:renew, map: '/papers/:id', provides: %i[html json]) { admin_save(admin_find(Sale, params[:id]), params[:sale]).to_s }
end
SampleProject::Admin.controllers(:enclosures, parent: :buyers) do
  admin_page 'Sale', title: :number, fields: [:number]
  get(:index) { 'Enclosures' }
  %i[show edit delete].each { |name| get(name, with: :id) { name.to_s } }
end
SampleProject::Admin.controllers(:tours, map: '/tours/:kind') do
  admin_page 'Visit', title: :title, fields: [:title]
  get(:index) { params[:kind] }
end
SampleProject::Admin.controllers(:stamps) do
  admin_page 'Claim', title: :title, fields: [:title]
  put(:update, with: :id) { 'Stamped' }
end
SampleProject::Admin.controllers(:raw) do
  put(:update, map: '/papers/:id') { pass }
  post(:create) { admin_save(Team.new, params[:team]).to_s }
  put(:renew, map: '/raw/sales/:id') { admin_save(admin_find(Sale, params[:id]), params[:sale]).to_s }
  post(:change_many) { admin_change(Sale, params)[:success] ? 'changed' : 'refused' }
  post(:hook, csrf_protection: false) { params[:closed] ? halt(403) : 'hooked' }
  before(:moved) { redirect '/moved' }
  post(:moved) { 'moved' }
  post(:named, map: '/raw/named/create') { admin_save(Team.new, params[:team], true, [:title]).to_s }
end
MORE_PAGES.replace(%w[dispatch reminders back/office enclosures tours stamps].to_h { |name| [name, SampleProject::Admin.admin_pages.delete(name)] })
