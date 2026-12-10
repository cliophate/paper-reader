export interface ArticleLabel {
  id: number
  title: string
}

export interface LabelSummary extends ArticleLabel {
  count: number
  unreadCount: number
}
