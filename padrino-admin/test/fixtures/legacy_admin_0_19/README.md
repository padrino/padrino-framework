An admin as Padrino 0.19.0's generators wrote it (`padrino g project legacy -d sequel -a sqlite -e erb -t none`, then
`padrino g admin`, `padrino g model post title:string body:text` and `padrino g admin_page post`), kept to the files
needed to boot it. It stands for the admins projects already have, so don't regenerate, edit or restyle it.
test_legacy_admin.rb boots a copy of it on the current gems. Its Gemfile was left out, so the copy boots on the
repository's bundle, and legacy_admin_runner.rb stands in for the `BCrypt::Password` the account model uses, since
bcrypt isn't bundled for the tests.
