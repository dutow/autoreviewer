class SearchController < ApplicationController
  def index
    @q = params[:q].to_s.strip
    @text = params[:in] == "text"
    return if @q.blank?

    if @text
      @hits = Document.search(@q)
    else
      like = ReviewVersion.arel_table[:title].matches("%#{ReviewVersion.sanitize_sql_like(@q)}%", "\\")
      @reviews = filtered_reviews(ReviewVersion.newest_first.where(like))
    end
  end
end
