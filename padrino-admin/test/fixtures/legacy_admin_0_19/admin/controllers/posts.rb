Legacy::Admin.controllers :posts do
  get :index do
    @title = 'Posts'
    @posts = Post.all
    render 'posts/index'
  end

  get :new do
    @title = pat(:new_title, model: 'post')
    @post = Post.new
    render 'posts/new'
  end

  post :create do
    @post = Post.new(params[:post])
    if (@post.save rescue false)
      @title = pat(:create_title, model: "post #{@post.id}")
      flash[:success] = pat(:create_success, model: 'Post')
      params[:save_and_continue] ? redirect(url(:posts, :edit, id: @post.id)) : redirect(url(:posts, :index))
    else
      @title = pat(:create_title, model: 'post')
      flash.now[:error] = pat(:create_error, model: 'post')
      render 'posts/new'
    end
  end

  get :edit, with: :id do
    @title = pat(:edit_title, model: "post #{params[:id]}")
    @post = Post[params[:id]]
    if @post
      render 'posts/edit'
    else
      halt 404
    end
  end

  put :update, with: :id do
    @title = pat(:update_title, model: "post #{params[:id]}")
    @post = Post[params[:id]]
    if @post
      if @post.modified! && @post.update(params[:post])
        flash[:success] = pat(:update_success, model: 'Post', id: params[:id])
        params[:save_and_continue] ?
          redirect(url(:posts, :edit, id: @post.id)) :
          redirect(url(:posts, :index))
      else
        flash.now[:error] = pat(:update_error, model: 'post')
        render 'posts/edit'
      end
    else
      halt 404
    end
  end

  delete :destroy, with: :id do
    @title = 'Posts'
    post = Post[params[:id]]
    if post
      if post.destroy
        flash[:success] = pat(:delete_success, model: 'Post', id: params[:id])
      else
        flash[:error] = pat(:delete_error, model: 'post')
      end
      redirect url(:posts, :index)
    else
      halt 404
    end
  end

  delete :destroy_many do
    @title = 'Posts'
    unless params[:post_ids]
      flash[:error] = pat(:destroy_many_error, model: 'post')
      redirect(url(:posts, :index))
    end
    ids = params[:post_ids].split(',').map(&:strip)
    posts = Post.where(id: ids)
    
    if posts.destroy
    
      flash[:success] = pat(:destroy_many_success, model: 'Posts', ids: ids.join(', '))
    end
    redirect url(:posts, :index)
  end
end
