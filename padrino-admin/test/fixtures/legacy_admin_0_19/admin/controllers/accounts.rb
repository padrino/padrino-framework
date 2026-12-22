Legacy::Admin.controllers :accounts do
  get :index do
    @title = 'Accounts'
    @accounts = Account.all
    render 'accounts/index'
  end

  get :new do
    @title = pat(:new_title, model: 'account')
    @account = Account.new
    render 'accounts/new'
  end

  post :create do
    @account = Account.new(params[:account])
    if (@account.save rescue false)
      @title = pat(:create_title, model: "account #{@account.id}")
      flash[:success] = pat(:create_success, model: 'Account')
      params[:save_and_continue] ? redirect(url(:accounts, :edit, id: @account.id)) : redirect(url(:accounts, :index))
    else
      @title = pat(:create_title, model: 'account')
      flash.now[:error] = pat(:create_error, model: 'account')
      render 'accounts/new'
    end
  end

  get :edit, with: :id do
    @title = pat(:edit_title, model: "account #{params[:id]}")
    @account = Account[params[:id]]
    if @account
      render 'accounts/edit'
    else
      halt 404
    end
  end

  put :update, with: :id do
    @title = pat(:update_title, model: "account #{params[:id]}")
    @account = Account[params[:id]]
    if @account
      if @account.modified! && @account.update(params[:account])
        flash[:success] = pat(:update_success, model: 'Account', id: params[:id])
        params[:save_and_continue] ?
          redirect(url(:accounts, :edit, id: @account.id)) :
          redirect(url(:accounts, :index))
      else
        flash.now[:error] = pat(:update_error, model: 'account')
        render 'accounts/edit'
      end
    else
      halt 404
    end
  end

  delete :destroy, with: :id do
    @title = 'Accounts'
    account = Account[params[:id]]
    if account
      if account != current_account && account.destroy
        flash[:success] = pat(:delete_success, model: 'Account', id: params[:id])
      else
        flash[:error] = pat(:delete_error, model: 'account')
      end
      redirect url(:accounts, :index)
    else
      halt 404
    end
  end

  delete :destroy_many do
    @title = 'Accounts'
    unless params[:account_ids]
      flash[:error] = pat(:destroy_many_error, model: 'account')
      redirect(url(:accounts, :index))
    end
    ids = params[:account_ids].split(',').map(&:strip)
    accounts = Account.where(id: ids)
    
    if accounts.include? current_account
      flash[:error] = pat(:delete_error, model: 'account')
    elsif accounts.destroy
    
      flash[:success] = pat(:destroy_many_success, model: 'Accounts', ids: ids.join(', '))
    end
    redirect url(:accounts, :index)
  end
end
