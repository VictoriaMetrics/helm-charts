package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"maps"
	"path/filepath"
	"regexp"
	"slices"
	"strings"

	"github.com/VictoriaMetrics/metricsql"
	"go.yaml.in/yaml/v3"
)

type ruleCRD struct {
	Spec ruleSpec `yaml:"spec"`
}

type ruleSpec struct {
	Groups []ruleGroup `yaml:"groups"`
}

type ruleGroup struct {
	Name  string         `yaml:"name"`
	Rules []rule         `yaml:"rules"`
	XXX   map[string]any `yaml:",inline"`
}

type rule struct {
	Record      string            `yaml:"record,omitempty"`
	Alert       string            `yaml:"alert,omitempty"`
	Expr        string            `yaml:"expr"`
	For         string            `yaml:"for,omitempty"`
	Labels      map[string]string `yaml:"labels,omitempty"`
	Annotations map[string]string `yaml:"annotations,omitempty"`
	XXX         map[string]any    `yaml:",inline"`
}

func reconcileRules(ctx context.Context, kube *syncClient, cfg *rulesConfig, common commonConfig, rawByURL map[string][]byte, prune bool) error {
	existing, err := kube.listManagedVMRules(ctx)
	if err != nil {
		return fmt.Errorf("list managed vmrules: %w", err)
	}
	seen := make(map[string]bool)
	var errs []error

	for _, src := range cfg.Sources {
		raw, ok := rawByURL[src.URL]
		if !ok {
			continue
		}
		groups, err := parseRuleGroups(raw, src.URL)
		if err != nil {
			errs = append(errs, fmt.Errorf("parse rules from %q: %w", src.URL, err))
			continue
		}
		for _, g := range groups {
			gc, _ := lookupGroup(cfg.Groups, g.Name)
			if gc.Enabled != nil && !*gc.Enabled {
				log.Printf("skipping disabled rule group %q", g.Name)
				continue
			}
			filtered := make([]rule, 0, len(g.Rules))
			for _, r := range g.Rules {
				if ruleDisabled(matchingOverrides(cfg.Rules, r)) || ruleDisabled(matchingOverrides(gc.Rules, r)) {
					continue
				}
				filtered = append(filtered, r)
			}
			g.Rules = filtered
			patchRuleGroup(&g, cfg, common)
			vmruleName := ruleGroupVMRuleName(kube.resourcePrefix, g.Name)
			groupDefaults := make(map[string]any, len(cfg.Common.Group.Spec.XXX)+len(gc.Spec.XXX))
			maps.Copy(groupDefaults, cfg.Common.Group.Spec.XXX)
			maps.Copy(groupDefaults, gc.Spec.XXX)
			if err := kube.applyVMRule(ctx, vmruleName, ruleGroupToSpec(g, groupDefaults), cfg.Common.Labels, cfg.Common.Annotations); err != nil {
				errs = append(errs, fmt.Errorf("apply vmrule %q: %w", vmruleName, err))
				continue
			}
			log.Printf("applied vmrule %q (%d rules)", vmruleName, len(g.Rules))
			seen[vmruleName] = true
		}
	}

	if len(errs) > 0 {
		return errors.Join(errs...)
	}
	if !prune {
		return nil
	}
	for _, name := range existing {
		if seen[name] {
			continue
		}
		if err := kube.deleteVMRule(ctx, name); err != nil {
			errs = append(errs, fmt.Errorf("delete orphaned vmrule %q: %w", name, err))
			continue
		}
		log.Printf("deleted orphaned vmrule %q", name)
	}
	return errors.Join(errs...)
}

func parseRuleGroups(raw []byte, srcURL string) ([]ruleGroup, error) {
	raw = trimBOM(raw)
	ext := strings.ToLower(filepath.Ext(srcURL))
	switch ext {
	case ".yml", ".yaml":
		var crd ruleCRD
		if err := yaml.Unmarshal(raw, &crd); err != nil {
			return nil, fmt.Errorf("unmarshal: %w", err)
		}
		if len(crd.Spec.Groups) > 0 {
			return crd.Spec.Groups, nil
		}
		var spec ruleSpec
		if err := yaml.Unmarshal(raw, &spec); err != nil {
			return nil, fmt.Errorf("unmarshal spec: %w", err)
		}
		return spec.Groups, nil
	default:
		return nil, fmt.Errorf("unsupported extension %q for rules", ext)
	}
}

func patchRuleGroup(g *ruleGroup, cfg *rulesConfig, common commonConfig) {
	additionalLabels := cfg.Common.ExtraGroupByLabels
	jobNamespaces := cfg.Common.JobNamespaces
	labelRewrites := cfg.Common.LabelRewrites
	if gc, ok := lookupGroup(cfg.Groups, g.Name); ok {
		if gc.ExtraGroupByLabels != nil {
			additionalLabels = gc.ExtraGroupByLabels
		}
		if len(gc.JobNamespaces) > 0 {
			merged := make(map[string]string, len(jobNamespaces)+len(gc.JobNamespaces))
			maps.Copy(merged, jobNamespaces)
			maps.Copy(merged, gc.JobNamespaces)
			jobNamespaces = merged
		}
		if len(gc.LabelRewrites) > 0 {
			merged := make(map[string]labelRewrite, len(labelRewrites)+len(gc.LabelRewrites))
			maps.Copy(merged, labelRewrites)
			maps.Copy(merged, gc.LabelRewrites)
			labelRewrites = merged
		}
	}
	for i := range g.Rules {
		r := &g.Rules[i]
		patchRuleAnnotations(r, cfg, common.ClusterLabel)
		r.Expr = patchRuleExpr(r.Expr, additionalLabels, common, jobNamespaces, labelRewrites)
		applyRuleDefaults(r, cfg, g.Name)
	}
}

func applyRuleDefaults(r *rule, cfg *rulesConfig, groupName string) {
	upstream := rule{Alert: r.Alert, Record: r.Record, Labels: maps.Clone(r.Labels)}
	mergeRule(r, cfg.Common.Rule.Spec)
	if r.Alert != "" {
		mergeRule(r, cfg.Common.Alerting.Spec)
	} else if r.Record != "" {
		mergeRule(r, cfg.Common.Recording.Spec)
	}
	for _, ro := range matchingOverrides(cfg.Rules, upstream) {
		mergeRule(r, ro.Spec)
	}
	gc, _ := lookupGroup(cfg.Groups, groupName)
	mergeRule(r, gc.Rule.Spec)
	if r.Alert != "" {
		mergeRule(r, gc.Alerting.Spec)
	} else if r.Record != "" {
		mergeRule(r, gc.Recording.Spec)
	}
	for _, ro := range matchingOverrides(gc.Rules, upstream) {
		mergeRule(r, ro.Spec)
	}
}

type ruleSelector struct {
	name    string
	filters []metricsql.LabelFilter
}

func parseRuleSelector(key string) (ruleSelector, error) {
	if !strings.Contains(key, "{") {
		return ruleSelector{name: key}, nil
	}
	invalid := fmt.Errorf("invalid rule key %q: expected a rule name with optional label filters, e.g. `Alert{severity=\"warning\"}`", key)
	e, err := metricsql.Parse(key)
	if err != nil {
		return ruleSelector{}, fmt.Errorf("%w: %w", invalid, err)
	}
	me, ok := e.(*metricsql.MetricExpr)
	if !ok || len(me.LabelFilterss) != 1 {
		return ruleSelector{}, invalid
	}
	lfs := me.LabelFilterss[0]
	if len(lfs) == 0 || lfs[0].Label != "__name__" || lfs[0].IsRegexp || lfs[0].IsNegative {
		return ruleSelector{}, invalid
	}
	for _, lf := range lfs[1:] {
		if lf.IsRegexp {
			if _, err := regexp.Compile(anchored(lf.Value)); err != nil {
				return ruleSelector{}, fmt.Errorf("%w: %w", invalid, err)
			}
		}
	}
	return ruleSelector{name: lfs[0].Value, filters: lfs[1:]}, nil
}

func anchored(re string) string {
	return "^(?:" + re + ")$"
}

func (s ruleSelector) matches(r rule) bool {
	name := r.Alert
	if name == "" {
		name = r.Record
	}
	if s.name != name {
		return false
	}
	for _, f := range s.filters {
		v := r.Labels[f.Label]
		ok := v == f.Value
		if f.IsRegexp {
			ok = regexp.MustCompile(anchored(f.Value)).MatchString(v)
		}
		if ok == f.IsNegative {
			return false
		}
	}
	return true
}

func matchingOverrides(overrides map[string]ruleOverride, r rule) []ruleOverride {
	type match struct {
		key     string
		exact   int
		filters int
	}
	var matches []match
	for key := range overrides {
		sel, err := parseRuleSelector(key)
		if err != nil || !sel.matches(r) {
			continue
		}
		m := match{key: key, filters: len(sel.filters)}
		for _, f := range sel.filters {
			if !f.IsRegexp && !f.IsNegative {
				m.exact++
			}
		}
		matches = append(matches, m)
	}
	slices.SortFunc(matches, func(a, b match) int {
		if a.exact != b.exact {
			return a.exact - b.exact
		}
		if a.filters != b.filters {
			return a.filters - b.filters
		}
		return strings.Compare(a.key, b.key)
	})
	result := make([]ruleOverride, 0, len(matches))
	for _, m := range matches {
		result = append(result, overrides[m.key])
	}
	return result
}

func ruleDisabled(overrides []ruleOverride) bool {
	disabled := false
	for _, ro := range overrides {
		if ro.Enabled != nil {
			disabled = !*ro.Enabled
		}
	}
	return disabled
}

// lookupGroup finds a groupOverride for the given upstream group name, trying:
// 1. exact match
// 2. without the ".rules" suffix (e.g. "kubelet.rules" → "kubelet")
// 3. camelCase of the above (e.g. "kubernetes-apps" → "kubernetesApps")
func lookupGroup(groups map[string]groupOverride, name string) (groupOverride, bool) {
	if g, ok := groups[name]; ok {
		return g, true
	}
	trimmed := strings.TrimSuffix(name, ".rules")
	if trimmed != name {
		if g, ok := groups[trimmed]; ok {
			return g, true
		}
		if cc := toCamelCase(trimmed); cc != trimmed {
			if g, ok := groups[cc]; ok {
				return g, true
			}
		}
	}
	if cc := toCamelCase(name); cc != name {
		if g, ok := groups[cc]; ok {
			return g, true
		}
	}
	return groupOverride{}, false
}

// toCamelCase converts a kebab-case / dot.case / snake_case string to camelCase.
func toCamelCase(s string) string {
	parts := strings.FieldsFunc(s, func(r rune) bool {
		return r == '.' || r == '-' || r == '_'
	})
	if len(parts) <= 1 {
		return s
	}
	var b strings.Builder
	b.WriteString(parts[0])
	for _, p := range parts[1:] {
		if len(p) > 0 {
			b.WriteString(strings.ToUpper(p[:1]))
			b.WriteString(p[1:])
		}
	}
	return b.String()
}

func mergeRule(dst *rule, src rule) {
	if src.For != "" {
		dst.For = src.For
	}
	if src.Expr != "" {
		dst.Expr = src.Expr
	}
	if len(src.Labels) > 0 {
		if dst.Labels == nil {
			dst.Labels = make(map[string]string, len(src.Labels))
		}
		maps.Copy(dst.Labels, src.Labels)
	}
	if len(src.Annotations) > 0 {
		if dst.Annotations == nil {
			dst.Annotations = make(map[string]string, len(src.Annotations))
		}
		maps.Copy(dst.Annotations, src.Annotations)
	}
	if len(src.XXX) > 0 {
		if dst.XXX == nil {
			dst.XXX = make(map[string]any, len(src.XXX))
		}
		maps.Copy(dst.XXX, src.XXX)
	}
}

func patchRuleAnnotations(r *rule, cfg *rulesConfig, clusterLabel string) {
	for k, v := range r.Annotations {
		switch {
		case cfg.Common.RunbookURL != "" && strings.HasPrefix(v, "https://runbooks.prometheus-operator.dev/runbooks"):
			r.Annotations[k] = strings.ReplaceAll(v, "https://runbooks.prometheus-operator.dev/runbooks", cfg.Common.RunbookURL)
		case cfg.Common.GrafanaURL != "" && strings.HasPrefix(v, "http://localhost:3000"):
			v = strings.ReplaceAll(v, "http://localhost:3000", cfg.Common.GrafanaURL)
			r.Annotations[k] = strings.ReplaceAll(v, "$labels.cluster", "$labels."+clusterLabel)
		case strings.Contains(v, "$labels.cluster"):
			r.Annotations[k] = strings.ReplaceAll(v, "$labels.cluster", "$labels."+clusterLabel)
		}
	}
}

func patchRuleExpr(expr string, extraGroupByLabels []string, common commonConfig, jobNamespaces map[string]string, labelRewrites map[string]labelRewrite) string {
	if expr == "" {
		return expr
	}
	e, err := metricsql.ParseWithVars(expr, true)
	if err != nil {
		return expr
	}

	cl := common.ClusterLabel
	modifierFn := func(m *metricsql.ModifierExpr) {
		if m.Op != "by" && m.Op != "on" {
			return
		}
		found := false
		for i := range m.Args {
			switch m.Args[i] {
			case "cluster":
				m.Args[i] = cl
				found = true
			case cl:
				found = true
			}
		}
		if common.Multicluster && !found {
			m.Args = append(m.Args, cl)
		}
		for _, label := range extraGroupByLabels {
			if !slices.Contains(m.Args, label) {
				m.Args = append(m.Args, label)
			}
		}
	}

	var allGroupLabels []string
	if common.Multicluster {
		allGroupLabels = append([]string{cl}, extraGroupByLabels...)
	} else {
		allGroupLabels = extraGroupByLabels
	}

	metricsql.VisitAll(e, func(ex metricsql.Expr) {
		switch t := ex.(type) {
		case *metricsql.BinaryOpExpr:
			modifierFn(&t.JoinModifier)
			modifierFn(&t.GroupModifier)
		case *metricsql.AggrFuncExpr:
			modifierFn(&t.Modifier)
			if t.Modifier.Op == "" && len(allGroupLabels) > 0 {
				t.Modifier.Op = "by"
				t.Modifier.Args = append(t.Modifier.Args, allGroupLabels...)
			}
		case *metricsql.MetricExpr:
			if len(jobNamespaces) == 0 && len(labelRewrites) == 0 {
				return
			}
			for i, group := range t.LabelFilterss {
				jobValue, hasJob := "", false
				for _, f := range group {
					if f.Label == "job" && !f.IsNegative && !f.IsRegexp {
						jobValue, hasJob = f.Value, true
					}
				}
				if !hasJob {
					continue
				}
				if ns, ok := jobNamespaces[jobValue]; ok {
					group = setLabelFilterValue(group, "namespace", ns)
				}
				for key, rw := range labelRewrites {
					name := rw.Name
					if name == "" {
						name = key
					}
					if rw.Match == jobValue {
						group = setLabelFilterValue(group, name, rw.Value)
					}
				}
				t.LabelFilterss[i] = group
			}
		}
	})
	return string(e.AppendString(nil))
}

func setLabelFilterValue(group []metricsql.LabelFilter, label, newValue string) []metricsql.LabelFilter {
	for i := range group {
		if group[i].Label == label && !group[i].IsNegative && !group[i].IsRegexp {
			if group[i].Value != newValue {
				group[i].Value = newValue
				group[i].IsRegexp = true
			}
			return group
		}
	}
	return append(group, metricsql.LabelFilter{
		Label:    label,
		Value:    newValue,
		IsRegexp: true,
	})
}

const maxResourceNameLen = 253

func ruleGroupVMRuleName(prefix, groupName string) string {
	name := strings.ToLower(groupName)
	name = strings.NewReplacer(".", "-", "_", "-", " ", "-").Replace(name)
	return clampResourceName(prefix + "-rule-" + name)
}

func clampResourceName(name string) string {
	if len(name) <= maxResourceNameLen {
		return name
	}
	log.Printf("warning: resource name %q truncated to %d characters", name, maxResourceNameLen)
	return name[:maxResourceNameLen]
}

func ruleGroupToSpec(g ruleGroup, groupDefaults map[string]any) map[string]any {
	rules := make([]map[string]any, 0, len(g.Rules))
	for _, r := range g.Rules {
		m := map[string]any{"expr": r.Expr}
		if r.Alert != "" {
			m["alert"] = r.Alert
		}
		if r.Record != "" {
			m["record"] = r.Record
		}
		if r.For != "" {
			m["for"] = r.For
		}
		if len(r.Labels) > 0 {
			m["labels"] = r.Labels
		}
		if len(r.Annotations) > 0 {
			m["annotations"] = r.Annotations
		}
		maps.Copy(m, r.XXX)
		rules = append(rules, m)
	}
	group := map[string]any{"name": g.Name, "rules": rules}
	maps.Copy(group, groupDefaults)
	maps.Copy(group, g.XXX)
	return map[string]any{
		"groups": []map[string]any{group},
	}
}
