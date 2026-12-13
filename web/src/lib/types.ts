export type Id = string;

export interface Profile { id: Id; full_name: string; avatar_url: string | null }
export interface Organization { id: Id; name: string; slug: string; logo_url: string | null; created_at: string }
export interface Role { id: Id; org_id: Id; key: string; name: string; description: string | null; is_system: boolean }
export interface Membership {
  id: Id; org_id: Id; user_id: Id; role_id: Id; department_id: Id | null;
  job_title: string | null; status: 'active' | 'suspended'; created_at: string;
}
export interface Notification {
  id: Id; org_id: Id; user_id: Id; type: string; title: string; body: string | null;
  link: string | null; read_at: string | null; created_at: string;
}
export interface Dashboard { id: Id; org_id: Id; name: string; owner_id: Id | null; role_key: string | null; is_default: boolean; layout: WidgetConfig[] }

export type WidgetType =
  | 'kpi_row' | 'pipeline_value' | 'won_by_month' | 'tasks_by_status'
  | 'pending_approvals' | 'recent_activity' | 'headcount' | 'top_performers';
export interface WidgetConfig { id: string; type: WidgetType; w?: 6 | 12 }

export interface Analytics {
  kpis: {
    open_deals: number; pipeline_value: number; won_value_30d: number; win_rate: number | null;
    active_projects: number; open_tasks: number; overdue_tasks: number; pending_approvals: number; headcount: number;
  };
  deals_by_stage: { stage: string; count: number; value: number }[];
  won_by_month: { month: string; value: number }[];
  tasks_by_column: { name: string; count: number }[];
  headcount_by_department: { name: string; count: number }[];
  approvals_by_status: Record<string, number>;
  top_performers: { user_id: Id; name: string; won_value: number; deals: number }[];
}

export interface Approval {
  id: Id; org_id: Id; type: string; title: string; description: string | null; amount: number | null;
  requested_by: Id; status: 'pending' | 'approved' | 'rejected' | 'cancelled';
  decided_by: Id | null; decided_at: string | null; decision_note: string | null; created_at: string;
}
export interface AuditLog {
  id: number; org_id: Id; actor_id: Id | null; action: 'insert' | 'update' | 'delete';
  entity_type: string; entity_id: string | null; summary: string | null; changes: Record<string, unknown> | null; created_at: string;
}
