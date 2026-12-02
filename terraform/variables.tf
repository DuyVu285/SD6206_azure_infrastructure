variable "subscription_id" {
  description = "Azure subscription ID assigned for the lab."
  type        = string
}

variable "location" {
  description = "Azure region approved for the lab."
  type        = string
}

variable "project_name" {
  description = "Prefix used for lab resource names."
  type        = string
  default     = "sd6206-msa"
}

variable "acr_name" {
  description = "Globally unique Azure Container Registry name."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9]{5,50}$", var.acr_name))
    error_message = "Use 5 to 50 lowercase letters and digits."
  }
}

variable "aks_admin_group_object_ids" {
  description = "Entra security group object IDs for the lab cluster administrators."
  type        = set(string)

  validation {
    condition     = length(var.aks_admin_group_object_ids) > 0
    error_message = "Supply at least one cluster administrator group."
  }
}

variable "node_vm_size" {
  description = "An x86-64 VM SKU available in the lab subscription and region."
  type        = string
  default     = "Standard_D2as_v5"
}
