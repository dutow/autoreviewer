module PeopleHelper
  def author_names(meta)
    list = meta.is_a?(Hash) ? meta["authors"] : nil
    return [] unless list.is_a?(Array)
    list.filter_map { |a| a["name"] if a.is_a?(Hash) && a["name"].is_a?(String) && !a["name"].empty? }.uniq
  end
end
