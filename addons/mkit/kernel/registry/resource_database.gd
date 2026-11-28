class_name ResourceDatabase
extends Resource
## 说明：`ResourceDatabase` 是 内容注册 的资源数据库，负责把一组资源交给 ContentService 批量注册。
## 上游：通常由同领域服务、controller、组件或内容资源创建或调用。
## 下游：会连接 mkit 的服务、组件、资源或事件管线，不直接依赖具体游戏内容。
## 使用：当项目需要在内容注册中复用这段契约或状态时使用它。
## 示例：`var instance := ResourceDatabase.new()`

## 资源数据库自身的稳定 id；用于区分资源来源和校验重复配置。
@export var database_id: String = ""
## 直接内嵌注册的资源列表；每个资源应能提供非空 content id。
@export var resources: Array[Resource] = []
## 延迟加载并注册的资源路径列表；每项应指向可 load 的 Resource。
@export var resource_paths: Array[String] = []


## 返回内嵌资源与成功加载的路径资源，按声明顺序收集。
## 每个无法加载的路径（包括空路径）向调用者提供的 errors 追加一条诊断，包含数据库来源、索引及路径。
## 不在此决定是否终止启动；ContentService 将这些错误纳入 validate_all()，由启动配置决定策略。
func get_all_resources(errors: Array[String]) -> Array[Resource]:
	var result: Array[Resource] = []
	result.append_array(resources)
	var source := database_id if not database_id.is_empty() else resource_path
	if source.is_empty():
		source = "<unnamed>"
	for index in range(resource_paths.size()):
		var path := resource_paths[index]
		var res: Resource = null
		# Do not invoke load() for absent/empty paths: the structured diagnostic is sufficient.
		if not path.strip_edges().is_empty() and ResourceLoader.exists(path):
			res = ResourceLoader.load(path)
		if res != null:
			result.append(res)
		else:
			errors.append("ResourceDatabase '%s' resource_paths[%d]: failed to load resource '%s'" % [source, index, path])
	return result
